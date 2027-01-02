import SwiftUI
import UIKit
import MOMDesign
import MOMJav
import MOMLTX

// MARK: - 识图搜索状态（并行覆盖 JAV 与 LTX）
@MainActor
final class FlashRecognitionSearchModel: ObservableObject {
    @Published var javItems: [JavItem] = []
    @Published var javLoading = false
    @Published var javLoadingMore = false
    @Published var javError: String?
    @Published var javHasMore = false

    @Published var ltxItems: [LTXItem] = []
    @Published var ltxLoading = false
    @Published var ltxError: String?

    private var javPage = 1
    private var activeToken = UUID()
    private var keyword = ""

    static let ltxLimit = 200

    func search(_ raw: String) async {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        keyword = trimmed
        let token = UUID()
        activeToken = token

        javItems = []
        javPage = 1
        javHasMore = false
        javError = nil
        javLoadingMore = false
        ltxItems = []
        ltxError = nil

        guard !trimmed.isEmpty else {
            javLoading = false
            ltxLoading = false
            return
        }

        javLoading = true
        ltxLoading = true

        // LTX 使用内置全量目录离线检索，先立即展示结果，再等待 JAV 全站索引返回。
        ltxItems = await LTXService.shared.search(trimmed, limit: Self.ltxLimit)
        ltxLoading = false

        do {
            let result = try await JavRankingSearchStore.shared.search(query: trimmed, page: 1)
            guard activeToken == token, !Task.isCancelled else { return }
            javItems = result.items
            javPage = result.page
            javHasMore = result.hasMore
            javLoading = false
        } catch is CancellationError {
            guard activeToken == token else { return }
            javLoading = false
        } catch {
            guard activeToken == token else { return }
            javLoading = false
            javError = error.localizedDescription
        }
    }

    func loadMoreJav() async {
        let trimmed = keyword
        guard !trimmed.isEmpty, !javLoading, !javLoadingMore, javHasMore else { return }
        let token = activeToken
        javLoadingMore = true
        do {
            let result = try await JavRankingSearchStore.shared.search(query: trimmed, page: javPage + 1)
            guard activeToken == token, !Task.isCancelled else { return }
            let existing = Set(javItems.map(\.id))
            javItems.append(contentsOf: result.items.filter { !existing.contains($0.id) })
            javPage = result.page
            javHasMore = result.hasMore
            javLoadingMore = false
        } catch is CancellationError {
            if activeToken == token { javLoadingMore = false }
        } catch {
            guard activeToken == token else { return }
            javLoadingMore = false
            if javItems.isEmpty { javError = error.localizedDescription }
        }
    }
}

// MARK: - 识图搜索结果页（JAV + LTX，以分组标题区分来源）
struct FlashRecognitionSearchView: View {
    let initialQuery: String
    let onClose: () -> Void

    @StateObject private var model = FlashRecognitionSearchModel()
    @State private var query: String

    init(initialQuery: String, onClose: @escaping () -> Void) {
        self.initialQuery = initialQuery
        self.onClose = onClose
        self._query = State(initialValue: initialQuery)
    }

    var body: some View {
        Group {
            if #available(iOS 16.0, *) {
                NavigationStack {
                    content
                }
            } else {
                NavigationView {
                    content
                }
                .navigationViewStyle(.stack)
            }
        }
        .task(id: initialQuery) {
            await model.search(initialQuery)
        }
    }

    private var content: some View {
        ZStack {
            DynamicBackground()
                .ignoresSafeArea()

            List {
                javSection
                ltxSection
            }
            .listStyle(.insetGrouped)
            .modifier(FlashRecognitionListChrome())
        }
        .navigationTitle("识图搜索")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "搜索番号/标题/女优"
        )
        .onSubmit(of: .search) {
            Task { await model.search(query) }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") {
                    onClose()
                }
            }
        }
    }

    // MARK: JAV 搜索结果

    @ViewBuilder
    private var javSection: some View {
        Section {
            if model.javLoading && model.javItems.isEmpty {
                loadingRow("正在搜索 JAV 结果（首次需下载全站索引）…")
            } else if let error = model.javError, model.javItems.isEmpty {
                errorRow(error) {
                    Task { await model.search(query) }
                }
            } else if model.javItems.isEmpty {
                emptyRow(symbol: "magnifyingglass", text: "未找到相关 JAV 结果")
            } else {
                ForEach(model.javItems) { item in
                    NavigationLink {
                        JavDetailView(item: item)
                    } label: {
                        javRow(item)
                    }
                    .listRowBackground(Color.clear)
                }
                if model.javHasMore {
                    Button {
                        Task { await model.loadMoreJav() }
                    } label: {
                        HStack(spacing: Space.xs) {
                            if model.javLoadingMore {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(model.javLoadingMore ? "加载中…" : "加载更多 JAV 结果")
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .disabled(model.javLoadingMore)
                    .listRowBackground(Color.clear)
                }
            }
        } header: {
            resultHeader(title: "JAV 搜索结果", count: model.javItems.count, loading: model.javLoading && !model.javItems.isEmpty)
        }
    }

    private func javRow(_ item: JavItem) -> some View {
        HStack(alignment: .top, spacing: Space.sm) {
            JavCoverImage(
                urlString: item.coverURLString,
                source: .javranking,
                contentMode: .fill,
                adaptsToOriginalAspect: false,
                fallbackAspectRatio: JavCoverAspect.ratio
            )
            .frame(width: 96, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !item.code.isEmpty {
                    Text(item.code)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !item.score.isEmpty {
                    Text("\(item.score) 分")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    // MARK: LTX 搜索结果

    @ViewBuilder
    private var ltxSection: some View {
        Section {
            if model.ltxLoading && model.ltxItems.isEmpty {
                loadingRow("正在搜索 LTX 结果…")
            } else if let error = model.ltxError, model.ltxItems.isEmpty {
                errorRow(error) {
                    Task { await model.search(query) }
                }
            } else if model.ltxItems.isEmpty {
                emptyRow(symbol: "magnifyingglass", text: "未找到相关 LTX 结果")
            } else {
                ForEach(model.ltxItems) { item in
                    NavigationLink {
                        LTXDetailView(item: item)
                    } label: {
                        ltxRow(item)
                    }
                    .listRowBackground(Color.clear)
                }
                if model.ltxItems.count >= FlashRecognitionSearchModel.ltxLimit {
                    Text("仅显示前 \(FlashRecognitionSearchModel.ltxLimit) 条 LTX 结果，可输入更精确的关键词缩小范围")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            }
        } header: {
            resultHeader(title: "LTX 搜索结果", count: model.ltxItems.count, loading: model.ltxLoading)
        }
    }

    private func ltxRow(_ item: LTXItem) -> some View {
        HStack(alignment: .top, spacing: Space.sm) {
            FlashLTXCoverThumb(urlString: item.coverURLString)
                .frame(width: 96, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !item.code.isEmpty {
                    Text(item.code)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                let actors = item.actors
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .prefix(2)
                    .joined(separator: " · ")
                if !actors.isEmpty {
                    Text(actors)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    // MARK: 通用行

    private func resultHeader(title: String, count: Int, loading: Bool) -> some View {
        HStack(spacing: Space.xs) {
            Text(title)
            if loading {
                ProgressView()
                    .controlSize(.mini)
            }
            Spacer(minLength: 0)
            if count > 0 {
                Text("\(count) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private func loadingRow(_ text: String) -> some View {
        HStack(spacing: Space.sm) {
            ProgressView()
                .controlSize(.small)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.clear)
    }

    private func emptyRow(symbol: String, text: String) -> some View {
        HStack(spacing: Space.sm) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .listRowBackground(Color.clear)
    }

    private func errorRow(_ message: String, retry: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: Space.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(StateColor.warningText)
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("重试", action: retry)
                    .font(.footnote.weight(.semibold))
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .listRowBackground(Color.clear)
    }
}

// MARK: - 透明分组列表与透明导航栏（让动态背景贯穿整页）

private struct FlashRecognitionListChrome: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                .toolbarBackground(.hidden, for: .navigationBar)
        } else {
            content
                .background(Color.clear)
        }
    }
}

// MARK: - LTX 搜索结果封面缩略图
private struct FlashLTXCoverThumb: View {
    let urlString: String
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: privacyMode ? 18 : 0)
                    .animation(Motion.control, value: privacyMode)
            } else if failed {
                Image(systemName: "photo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .controlSize(.mini)
            }
            if privacyMode, image != nil {
                PrivacyLockOverlay(maxSize: 34)
            }
        }
        .clipped()
        .task(id: urlString) {
            image = nil
            failed = false
            let loaded = await FlashSearchCoverCache.shared.load(urlString)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
    }
}

private final class FlashSearchCoverCache {
    static let shared = FlashSearchCoverCache()
    private let cache = NSCache<NSString, UIImage>()

    func load(_ raw: String) async -> UIImage? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !LTXCoverURL.isPlaceholder(trimmed),
              let url = URL(string: trimmed) else { return nil }
        if let hit = cache.object(forKey: trimmed as NSString) { return hit }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.setValue("https://ltxlib.dpdns.org/", forHTTPHeaderField: "Referer")
        request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
            cache.setObject(image, forKey: trimmed as NSString)
            return image
        } catch {
            return nil
        }
    }
}