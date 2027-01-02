import SwiftUI
import MOMDesign
import MOMGate

@MainActor
final class JavRankingDirectoryModel: ObservableObject {
    @Published var data: JavRankingDirectoryData?
    @Published var isLoading = false
    @Published var errorMessage: String?

    private var generation = UUID()

    func load(forceRefresh: Bool = false, existingData: JavRankingDirectoryData? = nil) async {
        if !forceRefresh, data != nil { return }
        let token = UUID()
        generation = token
        if data == nil { isLoading = true }
        errorMessage = nil
        do {
            let result = try await JavRankingSiteService.shared.loadRankingsDirectory(forceRefresh: forceRefresh)
            guard generation == token, !Task.isCancelled else { return }
            data = result
            isLoading = false
            var covers: [String] = []
            for section in result.sections {
                for card in section.cards { covers.append(contentsOf: card.posters.isEmpty ? [card.coverURL] : card.posters) }
            }
            JavImageLoader.shared.prefetch(covers, source: .javranking, concurrency: 10)
            MOMRuntimeLog.log("[Jav] 全部榜单已加载 sections=\(result.sections.count)")
        } catch is CancellationError {
            return
        } catch {
            guard generation == token else { return }
            isLoading = false
            if data == nil { errorMessage = error.localizedDescription }
            MOMRuntimeLog.log("[Jav] 全部榜单加载失败 error=\(error.localizedDescription)")
        }
    }
}

struct JavRankingDirectoryView: View {
    let zoomNamespace: Namespace.ID?
    @StateObject private var model = JavRankingDirectoryModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var selectedSource = "all"
    @State private var selectedScope = "all"
    @FocusState private var searchFocused: Bool

    private let sourceTabs: [(id: String, title: String)] = [
        ("all", "全部"),
        ("javranking", "JavRanking"),
        ("javdb", "JavDB"),
        ("javlibrary", "JavLibrary"),
        ("fanza", "FANZA"),
    ]
    private let scopeTabs: [(id: String, title: String)] = [
        ("all", "全部"),
        ("censored", "有码"),
        ("uncensored", "无码"),
        ("fc2", "FC2"),
        ("western", "欧美"),
    ]

    private var filteredSections: [JavRankingDirectorySection] {
        guard let data = model.data else { return [] }
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return data.sections.compactMap { section in
            let cards = section.cards.filter { card in
                if selectedSource != "all", card.source.lowercased() != selectedSource { return false }
                if selectedScope != "all", card.scope.lowercased() != selectedScope { return false }
                if !keyword.isEmpty {
                    let haystack = card.searchText + " " + card.title.lowercased() + " " + card.slug.lowercased()
                    if !haystack.contains(keyword) { return false }
                }
                return true
            }
            if cards.isEmpty { return nil }
            return JavRankingDirectorySection(id: section.id, title: section.title, cards: cards)
        }
    }

    private var hasActiveFilter: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedSource != "all" || selectedScope != "all"
    }

    private func resetFilters() {
        query = ""
        selectedSource = "all"
        selectedScope = "all"
        searchFocused = false
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack {
                DynamicBackground().ignoresSafeArea()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.md) {
                        Color.clear.frame(height: 0).id("jav-ranking-top")
                        headerArea
                        filterArea
                        contentArea(proxy: proxy)
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.bottom, Space.xxl)
                }
                .momScrollDismissKeyboard()
                .refreshable { await model.load(forceRefresh: true) }
            }
        }
        .navigationTitle("全部榜单")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load() }
    }

    private var headerArea: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.data?.title.isEmpty == false ? (model.data?.title ?? "全部排行榜") : "全部排行榜")
                .momScaledFont(26, weight: .black, maxScale: 1.6)
                .foregroundStyle(.primary)
            Text(model.data?.subtitle.isEmpty == false ? (model.data?.subtitle ?? "") : "按来源与制式筛选站点全部榜单")
                .momScaledFont(13, weight: .regular)
                .foregroundStyle(TextColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, Space.xs)
    }

    private var filterArea: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            searchField
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.xs) {
                    Text("来源")
                        .momScaledFont(12, weight: .semibold)
                        .foregroundStyle(TextColor.secondary)
                        .padding(.trailing, 2)
                    ForEach(sourceTabs, id: \.id) { tab in
                        JavRankingFilterChip(title: tab.title, selected: selectedSource == tab.id) {
                            selectedSource = tab.id
                        }
                    }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.xs) {
                    Text("制式")
                        .momScaledFont(12, weight: .semibold)
                        .foregroundStyle(TextColor.secondary)
                        .padding(.trailing, 2)
                    ForEach(scopeTabs, id: \.id) { tab in
                        JavRankingFilterChip(title: tab.title, selected: selectedScope == tab.id) {
                            selectedScope = tab.id
                        }
                    }
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "magnifyingglass")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(TextColor.secondary)
            TextField("搜索榜单名称、平台、年份、月份...", text: $query)
                .font(.subheadline)
                .focused($searchFocused)
                .disableAutocorrection(true)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(JavPressStyle(scale: 0.92))
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, Space.sm)
        .frame(height: 44)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
    }

    @ViewBuilder
    private func contentArea(proxy: ScrollViewProxy) -> some View {
        if model.data == nil && model.isLoading {
            JavRankingLoadingView(title: "正在载入全部榜单…")
        } else if model.data == nil, let errorMessage = model.errorMessage {
            JavRankingStateView(
                icon: "wifi.exclamationmark",
                title: "榜单加载失败",
                message: errorMessage,
                retryTitle: "重新加载",
                retry: { Task { await model.load(forceRefresh: true) } }
            )
        } else if filteredSections.isEmpty {
            JavRankingStateView(
                icon: "tray",
                title: "未找到匹配的榜单",
                message: "没有符合当前关键词、来源与制式条件的榜单。",
                retryTitle: hasActiveFilter ? "重置筛选" : nil,
                retry: hasActiveFilter ? { resetFilters() } : nil
            )
        } else {
            VStack(alignment: .leading, spacing: Space.lg) {
                ForEach(filteredSections) { section in
                    VStack(alignment: .leading, spacing: Space.sm) {
                        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                            Text(section.title)
                                .momScaledFont(19, weight: .bold, maxScale: 1.8)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                            Text("\(section.cards.count) 个")
                                .momScaledFont(12.5, weight: .medium)
                                .foregroundStyle(TextColor.secondary)
                        }
                        VStack(spacing: Space.sm) {
                            ForEach(section.cards) { card in
                                JavRankingDirectoryCardView(
                                    card: card,
                                    zoomSourceID: "javrank-dir-\(section.id)-\(card.slug)",
                                    zoomNamespace: zoomNamespace
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct JavRankingDirectoryCardView: View {
    let card: JavRankingDirectoryCard
    let zoomSourceID: String
    let zoomNamespace: Namespace.ID?

    private var route: JavRankingRoute? {
        JavRankingRoute.from(href: "/zh-hans/rankings/\(card.slug)/")
    }

    var body: some View {
        if let route {
            NavigationLink(destination: JavRankingRouteView(route: route, zoomNamespace: zoomNamespace, zoomID: zoomSourceID)) {
                Group {
                    switch card.style {
                    case .featured: featuredCard
                    case .month: monthCard
                    case .year: yearCard
                    case .standard: standardCard
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .javRankingZoomSource(id: zoomSourceID, namespace: zoomNamespace, cornerRadius: Radius.card)
            }
            .buttonStyle(JavPressStyle(scale: 0.97))
            .accessibilityLabel("\(card.title)，\(card.countText)")
        }
    }

    private var featuredCard: some View {
        ZStack(alignment: .bottomLeading) {
            JavCoverImage(urlString: card.coverURL, source: .javranking, contentMode: .fill)
                .frame(maxWidth: .infinity)
                .frame(height: 188)
                .clipped()
            LinearGradient(colors: [Color.black.opacity(0.05), Color.black.opacity(0.35), Color.black.opacity(0.86)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if !card.source.isEmpty {
                        JavRankingBadge(text: card.source, foreground: .white, background: Color.white.opacity(0.20))
                    }
                    if let badge = card.badge, !badge.isEmpty {
                        JavRankingBadge(text: badge, foreground: Brand.onAccent, background: Brand.accent)
                    }
                    Spacer(minLength: 0)
                    Text(card.countText)
                        .momScaledFont(12, weight: .semibold)
                        .foregroundStyle(.white.opacity(0.92))
                }
                Spacer(minLength: 0)
                Text(card.title)
                    .momScaledFont(20, weight: .black, maxScale: 1.6)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(Space.md)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 188)
        .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
        }
        .shadow(color: Color.black.opacity(0.16), radius: 10, x: 0, y: 4)
    }

    private var monthCard: some View {
        GlassCard(radius: Radius.card, padding: Space.sm) {
            HStack(alignment: .center, spacing: Space.sm) {
                ZStack(alignment: .bottomLeading) {
                    JavCoverImage(urlString: card.coverURL, source: .javranking, contentMode: .fill)
                        .frame(width: 92, height: 126)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    if let month = card.monthText, !month.isEmpty {
                        Text(month)
                            .momScaledFont(11.5, weight: .bold, maxScale: 1.4)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.66), in: Capsule())
                            .padding(5)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if !card.source.isEmpty {
                            JavRankingBadge(text: card.source, foreground: Brand.accentText, background: Brand.accent.opacity(0.10))
                        }
                        if let year = card.yearText, !year.isEmpty {
                            JavRankingBadge(text: year, foreground: .primary, background: Color.primary.opacity(0.07))
                        }
                    }
                    Text(card.title)
                        .momScaledFont(16.5, weight: .bold, maxScale: 1.6)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    HStack(spacing: 4) {
                        Text(card.countText)
                            .momScaledFont(12.5, weight: .medium)
                            .foregroundStyle(TextColor.secondary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(TextColor.secondary)
                    }
                }
                .frame(minHeight: 126, alignment: .topLeading)
            }
        }
    }

    private var yearCard: some View {
        ZStack(alignment: .leading) {
            JavCoverImage(urlString: card.coverURL, source: .javranking, contentMode: .fill)
                .frame(maxWidth: .infinity)
                .frame(height: 148)
                .clipped()
            LinearGradient(colors: [Color.black.opacity(0.82), Color.black.opacity(0.45), Color.black.opacity(0.18)], startPoint: .leading, endPoint: .trailing)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if !card.source.isEmpty {
                        JavRankingBadge(text: card.source, foreground: .white, background: Color.white.opacity(0.22))
                    }
                    if let year = card.yearText, !year.isEmpty {
                        Text(year)
                            .momScaledFont(12, weight: .bold)
                            .foregroundStyle(.white.opacity(0.92))
                    }
                }
                Text(card.title)
                    .momScaledFont(22, weight: .black, maxScale: 1.5)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(card.countText)
                    .momScaledFont(12.5, weight: .medium)
                    .foregroundStyle(.white.opacity(0.86))
            }
            .padding(Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 148)
        .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
        }
    }

    private var standardCard: some View {
        GlassCard(radius: Radius.card, padding: Space.sm) {
            HStack(spacing: Space.sm) {
                JavCoverImage(urlString: card.coverURL, source: .javranking, contentMode: .fill)
                    .frame(width: 76, height: 104)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                VStack(alignment: .leading, spacing: 5) {
                    Text(card.title)
                        .momScaledFont(16, weight: .bold)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(card.countText)
                        .momScaledFont(12.5, weight: .medium)
                        .foregroundStyle(TextColor.secondary)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 104, alignment: .topLeading)
                Spacer(minLength: 0)
            }
        }
    }
}