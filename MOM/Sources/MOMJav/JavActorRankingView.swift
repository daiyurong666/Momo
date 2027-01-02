import SwiftUI
import MOMDesign
import MOMGate

enum JavRankingFormat {
    private static let scoreFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        return formatter
    }()

    static func score(_ value: Int) -> String {
        let number = scoreFormatter.string(from: NSNumber(value: value)) ?? String(value)
        return "\(number) 分"
    }
}

enum JavActorCupFilter: String, CaseIterable, Identifiable {
    case all
    case aToC
    case dToE
    case fToG
    case hPlus

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .aToC: return "微乳 (A-C)"
        case .dToE: return "丰满 (D-E)"
        case .fToG: return "巨乳 (F-G)"
        case .hPlus: return "爆乳 (H+)"
        }
    }

    func matches(_ cup: String) -> Bool {
        guard self != .all else { return true }
        let letter = cup.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().first
        guard let letter else { return false }
        switch self {
        case .all: return true
        case .aToC: return ("A"..."C").contains(letter)
        case .dToE: return ("D"..."E").contains(letter)
        case .fToG: return ("F"..."G").contains(letter)
        case .hPlus: return letter >= "H" && letter <= "Z"
        }
    }
}

enum JavActorHeightFilter: String, CaseIterable, Identifiable {
    case all
    case petite
    case standard
    case tall

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .petite: return "娇小 (<155cm)"
        case .standard: return "标准 (155-164cm)"
        case .tall: return "高挑 (≥165cm)"
        }
    }

    func matches(_ height: Int) -> Bool {
        guard self != .all else { return true }
        guard height > 0 else { return false }
        switch self {
        case .all: return true
        case .petite: return height < 155
        case .standard: return height >= 155 && height <= 164
        case .tall: return height >= 165
        }
    }
}

enum JavActorAgeFilter: String, CaseIterable, Identifiable {
    case all
    case gen00
    case gen95
    case gen90
    case mature

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .gen00: return "00后 (<26岁)"
        case .gen95: return "95后 (26-30岁)"
        case .gen90: return "90后 (31-35岁)"
        case .mature: return "熟女 (≥36岁)"
        }
    }

    func matches(_ age: Int?) -> Bool {
        guard self != .all else { return true }
        guard let age else { return false }
        switch self {
        case .all: return true
        case .gen00: return age < 26
        case .gen95: return age >= 26 && age <= 30
        case .gen90: return age >= 31 && age <= 35
        case .mature: return age >= 36
        }
    }
}

enum JavActorViewMode: String, CaseIterable, Identifiable {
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
        case .compact: return 18
        }
    }
}

@MainActor
final class JavActorRankingModel: ObservableObject {
    @Published var region = "jav"
    @Published var data: JavRankingActorData?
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
            let result = try await JavRankingSiteService.shared.loadActorRanking(region: region, forceRefresh: forceRefresh)
            guard generation == token, !Task.isCancelled else { return }
            data = result
            loadedRegion = region
            isLoading = false
            JavImageLoader.shared.prefetch(result.actors.map(\.avatarURL), source: .javranking, concurrency: 12)
            MOMRuntimeLog.log("[Jav] 女优榜已加载 region=\(region) total=\(result.total) loaded=\(result.actors.count)")
        } catch is CancellationError {
            return
        } catch {
            guard generation == token else { return }
            isLoading = false
            if data == nil { errorMessage = error.localizedDescription }
            MOMRuntimeLog.log("[Jav] 女优榜加载失败 region=\(region) error=\(error.localizedDescription)")
        }
    }
}

struct JavActorRankingView: View {
    let initialRegion: String
    let zoomNamespace: Namespace.ID?

    @StateObject private var model = JavActorRankingModel()
    @State private var region = "jav"
    @State private var viewMode: JavActorViewMode = .compact
    @State private var cupFilter: JavActorCupFilter = .all
    @State private var heightFilter: JavActorHeightFilter = .all
    @State private var ageFilter: JavActorAgeFilter = .all
    @State private var page = 1

    init(initialRegion: String = "jav", zoomNamespace: Namespace.ID? = nil) {
        self.initialRegion = initialRegion == "western" ? "western" : "jav"
        self.zoomNamespace = zoomNamespace
        _region = State(initialValue: initialRegion == "western" ? "western" : "jav")
    }

    private var filteredActors: [JavRankingActor] {
        let actors = model.data?.actors ?? []
        let indexed = actors.enumerated().filter { _, actor in
            guard cupFilter.matches(actor.cup) else { return false }
            guard heightFilter.matches(actor.height) else { return false }
            guard ageFilter.matches(JavRankingDate.age(from: actor.birthDate)) else { return false }
            return true
        }
        return indexed.sorted { lhs, rhs in
            if lhs.element.rank != rhs.element.rank { return lhs.element.rank < rhs.element.rank }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private var pageSize: Int { viewMode.pageSize }

    private var totalPages: Int {
        max(1, Int(ceil(Double(filteredActors.count) / Double(pageSize))))
    }

    private var pagedActors: [JavRankingActor] {
        let list = filteredActors
        let safePage = min(max(1, page), totalPages)
        let start = (safePage - 1) * pageSize
        guard start < list.count else { return [] }
        return Array(list[start..<min(start + pageSize, list.count)])
    }

    private var hasActiveFilters: Bool {
        cupFilter != .all || heightFilter != .all || ageFilter != .all
    }

    private func resetFilters() {
        cupFilter = .all
        heightFilter = .all
        ageFilter = .all
        page = 1
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack {
                DynamicBackground().ignoresSafeArea()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.md) {
                        Color.clear.frame(height: 0).id("jav-ranking-top")
                        header
                        regionAndMode
                        filterArea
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
        .navigationTitle("女优榜")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: region) {
            page = 1
            await model.load(region: region)
        }
        .onChange(of: viewMode) { _ in page = 1 }
        .onChange(of: cupFilter) { _ in page = 1 }
        .onChange(of: heightFilter) { _ in page = 1 }
        .onChange(of: ageFilter) { _ in page = 1 }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text("女优榜")
                    .momScaledFont(27, weight: .black, maxScale: 1.6)
                    .foregroundStyle(.primary)
                Spacer(minLength: Space.xs)
            }
            Text("按女优战力积分排序，支持罩杯、身高、年龄段筛选与含代表作展示")
                .momScaledFont(13, weight: .regular)
                .foregroundStyle(TextColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let data = model.data, data.region == region {
                Text("已载入 \(data.actors.count) 位 · 站点总计 \(data.total) 位 · 当前筛选 \(filteredActors.count) 位")
                    .momScaledFont(12.5, weight: .medium)
                    .foregroundStyle(TextColor.secondary)
                    .padding(.top, 2)
            }
        }
        .padding(.top, Space.xs)
    }

    private var regionAndMode: some View {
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
                    ForEach(JavActorViewMode.allCases) { mode in
                        JavRankingFilterChip(title: "\(mode.title) · 每页\(mode.pageSize)", selected: viewMode == mode, horizontalPadding: 11, verticalPadding: 7) {
                            viewMode = mode
                        }
                    }
                }
            }
        }
    }

    private var filterArea: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.xs) {
                    Text("罩杯")
                        .momScaledFont(12, weight: .semibold)
                        .foregroundStyle(TextColor.secondary)
                    ForEach(JavActorCupFilter.allCases) { option in
                        JavRankingFilterChip(title: option.title, selected: cupFilter == option, horizontalPadding: 10, verticalPadding: 6) {
                            cupFilter = option
                        }
                    }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.xs) {
                    Text("身高")
                        .momScaledFont(12, weight: .semibold)
                        .foregroundStyle(TextColor.secondary)
                    ForEach(JavActorHeightFilter.allCases) { option in
                        JavRankingFilterChip(title: option.title, selected: heightFilter == option, horizontalPadding: 10, verticalPadding: 6) {
                            heightFilter = option
                        }
                    }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.xs) {
                    Text("年龄")
                        .momScaledFont(12, weight: .semibold)
                        .foregroundStyle(TextColor.secondary)
                    ForEach(JavActorAgeFilter.allCases) { option in
                        JavRankingFilterChip(title: option.title, selected: ageFilter == option, horizontalPadding: 10, verticalPadding: 6) {
                            ageFilter = option
                        }
                    }
                }
            }
            if hasActiveFilters {
                Button {
                    resetFilters()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.caption.weight(.bold))
                        Text("重置筛选")
                            .momScaledFont(12.5, weight: .semibold)
                    }
                    .foregroundStyle(Brand.accentText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .modifier(JavGlassCapsule())
                }
                .buttonStyle(JavPressStyle(scale: 0.94))
                .padding(.top, 2)
            }
        }
    }

    @ViewBuilder
    private func content(proxy: ScrollViewProxy) -> some View {
        if model.data == nil && model.isLoading {
            JavRankingLoadingView(title: "正在载入女优榜…")
        } else if model.data == nil, let errorMessage = model.errorMessage {
            JavRankingStateView(
                icon: "wifi.exclamationmark",
                title: "女优榜加载失败",
                message: errorMessage,
                retryTitle: "重新加载",
                retry: { Task { await model.load(region: region, forceRefresh: true) } }
            )
        } else if pagedActors.isEmpty {
            JavRankingStateView(
                icon: "person.2",
                title: "暂无符合条件的女优",
                message: "当前罩杯、身高、年龄组合下没有匹配人选，可重置筛选。",
                retryTitle: hasActiveFilters ? "重置筛选" : nil,
                retry: hasActiveFilters ? { resetFilters() } : nil
            )
        } else {
            if viewMode == .compact {
                LazyVStack(spacing: Space.xs) {
                    ForEach(pagedActors) { actor in
                        JavActorCompactRow(actor: actor, zoomNamespace: zoomNamespace)
                    }
                }
            } else {
                LazyVStack(spacing: Space.sm) {
                    ForEach(pagedActors) { actor in
                        JavActorShowcaseCard(actor: actor, zoomNamespace: zoomNamespace)
                    }
                }
            }
            JavRankingPagination(
                page: $page,
                totalPages: totalPages,
                totalCount: filteredActors.count,
                pageSize: pageSize,
                scrollProxy: proxy,
                scrollAnchorID: "jav-ranking-top"
            )
        }
    }
}

// MARK: - 紧凑模式行

private struct JavActorCompactRow: View {
    let actor: JavRankingActor
    let zoomNamespace: Namespace.ID?

    var body: some View {
        NavigationLink(destination: JavActorDetailView(slug: actor.slug, name: actor.name, zoomNamespace: zoomNamespace)) {
            GlassCard(radius: Radius.row, padding: 10) {
                HStack(spacing: Space.sm) {
                    ZStack(alignment: .topLeading) {
                        JavCoverImage(urlString: actor.avatarURL, source: .javranking, contentMode: .fill)
                            .frame(width: 66, height: 84)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
                        JavRankingBadge(text: "#\(actor.rank)", foreground: .white, background: Color.black.opacity(0.68))
                            .padding(4)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(actor.name)
                            .momScaledFont(16, weight: .bold, maxScale: 1.6)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(JavRankingFormat.score(actor.score))
                            .momScaledFont(13.5, weight: .bold)
                            .foregroundStyle(Brand.accentText)
                        if !actor.specs.isEmpty {
                            Text(actor.specs)
                                .momScaledFont(12.5, weight: .medium, maxScale: 1.5)
                                .foregroundStyle(TextColor.secondary)
                                .lineLimit(1)
                        }
                        if !actor.aliases.isEmpty {
                            Text(actor.aliases.joined(separator: " · "))
                                .momScaledFont(11.5, weight: .regular, maxScale: 1.4)
                                .foregroundStyle(TextColor.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(TextColor.secondary)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        }
        .buttonStyle(JavPressStyle(scale: 0.97))
        .accessibilityLabel("\(actor.name)，第 \(actor.rank) 名，\(JavRankingFormat.score(actor.score))")
    }
}

// MARK: - 含代表作模式

private struct JavActorShowcaseCard: View {
    let actor: JavRankingActor
    let zoomNamespace: Namespace.ID?

    var body: some View {
        GlassCard(radius: Radius.card, padding: Space.sm) {
            VStack(alignment: .leading, spacing: Space.sm) {
                NavigationLink(destination: JavActorDetailView(slug: actor.slug, name: actor.name, zoomNamespace: zoomNamespace)) {
                    HStack(alignment: .top, spacing: Space.sm) {
                        ZStack(alignment: .topLeading) {
                            JavCoverImage(urlString: actor.avatarURL, source: .javranking, contentMode: .fill)
                                .frame(width: 78, height: 102)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
                            JavRankingBadge(text: "#\(actor.rank)", foreground: .white, background: Color.black.opacity(0.68))
                                .padding(4)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(actor.name)
                                .momScaledFont(17, weight: .bold, maxScale: 1.6)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Text(JavRankingFormat.score(actor.score))
                                .momScaledFont(14, weight: .bold)
                                .foregroundStyle(Brand.accentText)
                            if !actor.specs.isEmpty {
                                Text(actor.specs)
                                    .momScaledFont(12.5, weight: .medium)
                                    .foregroundStyle(TextColor.secondary)
                                    .lineLimit(1)
                            }
                            if !actor.birthDate.isEmpty {
                                Text("出生 \(actor.birthDate)")
                                    .momScaledFont(11.5, weight: .regular)
                                    .foregroundStyle(TextColor.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(TextColor.secondary)
                            .padding(.top, 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(JavPressStyle(scale: 0.98))

                if !actor.topVideos.isEmpty {
                    Text("代表作品")
                        .momScaledFont(13, weight: .bold)
                        .foregroundStyle(.primary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: Space.xs) {
                            ForEach(actor.topVideos.prefix(4)) { video in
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