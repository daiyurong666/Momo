import SwiftUI
import MOMDesign
import MOMJav

// MARK: - 列表模型

@MainActor
final class LTXSelectModel: ObservableObject {
    @Published var category: LTXSelectCategory = .recent
    @Published var items: [LTXSelectItem] = []
    @Published var heatLabel: String = "最近加入"
    @Published var isLoading = false
    @Published var isRefreshing = false
    @Published var errorMessage: String?

    private var generation = UUID()
    private var didStart = false
    private var lastLoadedAt: Date?

    func start() async {
        guard !didStart else { return }
        didStart = true
        await load(force: false)
    }

    func select(_ next: LTXSelectCategory) async {
        guard next != category else { return }
        category = next
        // 切榜单立即清掉上一个榜单卡片，避免出现“标题是周热度、内容是日热度”的错位窗口。
        items = []
        errorMessage = nil
        if let cached = LTXSelectService.shared.cached(category: next) {
            apply(cached, for: next)
            prefetchCovers()
            return
        }
        await load(force: false)
    }

    func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        await load(force: true)
    }

    func retry() async {
        await load(force: true)
    }

    private func load(force: Bool) async {
        let requestID = UUID()
        generation = requestID
        let target = category
        if items.isEmpty { isLoading = true }
        errorMessage = nil
        if !force, let cached = LTXSelectService.shared.cached(category: target) {
            apply(cached, for: target)
            isLoading = false
            prefetchCovers()
            return
        }
        do {
            let response = try await LTXSelectService.shared.fetch(category: target, forceRefresh: force)
            guard generation == requestID, !Task.isCancelled else { return }
            apply(response, for: target)
            lastLoadedAt = Date()
            isLoading = false
            prefetchCovers()
        } catch is CancellationError {
            if generation == requestID { isLoading = false }
        } catch {
            guard generation == requestID else { return }
            isLoading = false
            // 切分类失败时不要保留上一个榜单的卡片，避免标题与内容错位。
            items = []
            errorMessage = error.localizedDescription
            MOMRuntimeLog.log("[LTXSelect] 榜单加载失败 category=\(target.rawValue) error=\(error.localizedDescription)")
        }
    }

    private func apply(_ response: LTXSelectResponse, for target: LTXSelectCategory) {
        items = response.items
        let fallback = target.heatLabel
        heatLabel = response.heatLabel?.isEmpty == false ? response.heatLabel! : fallback
    }

    private func prefetchCovers() {
        let covers = items.prefix(100).map(\.coverURL)
        JavImageLoader.shared.prefetch(Array(covers), source: .javranking, concurrency: 12)
    }
}

// MARK: - 发现页入口

/// 发现 → LTX精选：javcosmos 最近加入 / 评分最高 / 日热度榜 / 周热度榜 / 销量榜。
/// 封面瀑布流与 JAV 模块同款（JavCoverImage + 两列封面卡），点击进入 JavDetailView，
/// 详情元数据、磁力 / ed2k 与源站 HLS 秒播全部由本机 javcosmos 客户端解析，不走 JAV 内置四源。
public struct LTXSelectSection: View {
    @StateObject private var model = LTXSelectModel()
    @Namespace private var zoomNamespace

    private let embeddedInParentNavigation: Bool
    private let parentZoomNamespace: Namespace.ID?

    public init(embeddedInParentNavigation: Bool = true, parentZoomNamespace: Namespace.ID? = nil) {
        self.embeddedInParentNavigation = embeddedInParentNavigation
        self.parentZoomNamespace = parentZoomNamespace
    }

    private var activeZoomNamespace: Namespace.ID {
        parentZoomNamespace ?? zoomNamespace
    }

    public var body: some View {
        Group {
            if embeddedInParentNavigation {
                content
                    .hidesTabBar()
            } else {
                MOMNavigationStack {
                    content
                }
                .navigationViewStyle(.stack)
            }
        }
        .task { await model.start() }
    }

    private var content: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.md) {
                    header
                    categoryBar
                    stateArea
                }
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.xs)
                .padding(.bottom, Space.xxxl)
            }
            .refreshable { await model.refresh() }
        }
        .navigationTitle("LTX精选")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                Text("LTX精选")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                if !model.items.isEmpty {
                    Text("共 \(model.items.count) 部")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                Spacer(minLength: 0)
            }
            Text("javcosmos · \(model.category.summary) · 源站详情与源站 HLS 秒播")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.top, Space.xs)
    }

    private var categoryBar: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: Space.xs),
                GridItem(.flexible(), spacing: Space.xs),
                GridItem(.flexible(), spacing: Space.xs),
            ],
            spacing: Space.xs
        ) {
            ForEach(LTXSelectCategory.allCases) { category in
                let selected = category == model.category
                Button {
                    Task { await model.select(category) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: icon(for: category))
                            .font(.caption.weight(.semibold))
                        Text(category.title)
                            .font(.subheadline.weight(selected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.76)
                    }
                    .foregroundStyle(selected ? Brand.onAccent : Color.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        Capsule(style: .continuous)
                            .fill(selected ? Brand.accent : Color.primary.opacity(0.07))
                    )
                    .overlay {
                        Capsule(style: .continuous)
                            .stroke(selected ? Color.clear : Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.momRowPress)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityLabel("\(category.title)，\(category.summary)")
            }
        }
    }

    private func icon(for category: LTXSelectCategory) -> String {
        switch category {
        case .recent: return "clock.arrow.circlepath"
        case .rated: return "star.fill"
        case .daily: return "sun.max.fill"
        case .weekly: return "calendar"
        case .sales: return "chart.bar.fill"
        }
    }

    @ViewBuilder
    private var stateArea: some View {
        if model.isLoading && model.items.isEmpty {
            VStack(spacing: Space.sm) {
                ProgressView()
                Text("正在加载 \(model.category.title)…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 60)
        } else if model.items.isEmpty {
            VStack(spacing: Space.sm) {
                Image(systemName: "flame")
                    .font(.title2.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(model.errorMessage ?? "榜单暂时没有数据")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重新加载") {
                    Task { await model.retry() }
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else {
            if let error = model.errorMessage, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(StateColor.error)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: Space.sm, alignment: .top),
                    GridItem(.flexible(), spacing: Space.sm, alignment: .top)
                ],
                alignment: .leading,
                spacing: Space.md
            ) {
                ForEach(model.items) { item in
                    card(item)
                }
            }
        }
    }

    private func card(_ item: LTXSelectItem) -> some View {
        let target = item.javItem
        let zoomID = "ltxselect-\(item.id)"
        return NavigationLink {
            JavDetailView(item: target)
                .momZoomDestination(id: zoomID, in: activeZoomNamespace)
        } label: {
            VStack(alignment: .leading, spacing: Space.xs) {
                ZStack(alignment: .topLeading) {
                    JavCoverImage(
                        urlString: item.coverURL,
                        source: .javranking,
                        contentMode: .fit,
                        adaptsToOriginalAspect: true,
                        fallbackAspectRatio: 800.0 / 539.0
                    )
                    .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                    rankBadge(item.rank)
                        .padding(7)
                }
                tags(item)
                Text(item.displayTitle)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if !metaLine(item).isEmpty {
                    Text(metaLine(item))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
            .momZoomSource(id: zoomID, in: activeZoomNamespace, cornerRadius: Radius.thumb)
        }
        .buttonStyle(.momRowPress)
        .accessibilityLabel("\(model.category.title)第\(item.rank)名 \(item.displayCode) \(item.displayTitle)")
    }

    private func rankBadge(_ rank: Int) -> some View {
        Text("#\(rank)")
            .font(.caption2.weight(.bold).monospacedDigit())
            .foregroundStyle(Brand.onAccent)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Brand.accent, in: Capsule())
    }

    private func tags(_ item: LTXSelectItem) -> some View {
        HStack(spacing: 4) {
            if !item.code.isEmpty {
                Text(item.code)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }
            Text("LTX")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Brand.accent.opacity(0.16), in: Capsule())
            if !item.scoreText.isEmpty {
                Label(item.scoreText, systemImage: "star.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Brand.accentText)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Brand.accent.opacity(0.12), in: Capsule())
            }
            Spacer(minLength: 0)
        }
    }

    private func metaLine(_ item: LTXSelectItem) -> String {
        var parts: [String] = []
        if !item.releaseDate.isEmpty { parts.append(String(item.releaseDate.prefix(10))) }
        if item.heat > 0 { parts.append("\(item.heat) \(model.heatLabel)") }
        if !item.actorLine.isEmpty { parts.append(item.actorLine) }
        if parts.isEmpty { parts.append(model.category.summary) }
        return parts.joined(separator: " · ")
    }
}
