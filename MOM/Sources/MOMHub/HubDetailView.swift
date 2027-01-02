import SwiftUI
import UIKit
import MOMDesign

struct HubPlaybackRoute: Identifiable {
    let id = UUID()
    let subscription: ImportedSubscription
    let item: HubItem
    let episodes: [HubEpisode]
    let seasons: [HubItem]
    let seasonTitle: String
    let selectedEpisode: HubEpisode
    let playback: HubPlayback
    let referer: String
    let headers: [String: String]
    let sourceName: String
    let resumeAt: Double
}

@MainActor
final class HubDetailViewModel: ObservableObject {
    let subscription: ImportedSubscription
    let referer: String

    @Published var currentItem: HubItem
    @Published var detail: HubDetail?
    @Published var loading = false
    @Published var errorText: String?
    @Published var playbackBusy = false
    @Published var playbackError: String?
    @Published var route: HubPlaybackRoute?
    @Published var siteAccessMessage: String?

    private var runtime: HubRuntime?
    private var package: SubscriptionPackage?
    private var loadGeneration = 0

    init(subscription: ImportedSubscription, item: HubItem, referer: String) {
        self.subscription = subscription
        self.referer = referer
        self.currentItem = item
    }

    var display: HubDetail {
        if let detail { return detail }
        let count = min(max(currentItem.episodeCount, 1), HubModuleInfo.maxEpisodeCount)
        let episodes = currentItem.isPost ? [] : (1...max(count, 1)).map { HubEpisode(index: $0) }
        return HubDetail(
            item: currentItem, episodes: episodes, seasons: [],
            kind: currentItem.kind, seriesID: currentItem.seriesID, season: currentItem.season
        )
    }

    var effectiveReferer: String {
        if let origin = package?.primaryOrigin, !origin.isEmpty {
            return origin.hasSuffix("/") ? origin : origin + "/"
        }
        return referer.isEmpty ? "" : referer
    }

    /// 源站声明的季 + 当前条目 + 手动关联续作，统一成有序季列表。
    var displaySeasons: [HubItem] {
        var list = detail?.seasons ?? []
        var current = currentItem
        if current.seriesID == nil { current.seriesID = detail?.seriesID }
        if current.season == nil { current.season = detail?.season }
        if let index = list.firstIndex(where: { $0.id == current.id }) {
            list[index] = current
        } else {
            list.insert(current, at: 0)
        }
        for member in HubSeriesLinkStore.shared.members(sourceID: subscription.id, itemID: current.id) {
            if !list.contains(where: { $0.id == member.itemID }) {
                list.append(member.hubItem)
            }
        }
        var seen = Set<String>()
        list = list.filter { seen.insert($0.id).inserted }
        if list.count > 1, list.allSatisfy({ ($0.season ?? 0) > 0 }) {
            list.sort { ($0.season ?? 0) < ($1.season ?? 0) }
        }
        return list
    }

    var nextSeason: HubItem? {
        let list = displaySeasons
        guard list.count > 1, let index = list.firstIndex(where: { $0.id == currentItem.id }), index + 1 < list.count else { return nil }
        return list[index + 1]
    }

    func seasonLabel(for item: HubItem) -> String {
        if let season = item.season, season > 0 { return "第 \(season) 季" }
        if displaySeasons.count > 1 { return item.title }
        return "第 1 季"
    }

    var currentSeasonLabel: String {
        seasonLabel(for: currentItem)
    }

    func start() async {
        guard detail == nil, !loading else { return }
        await loadDetail()
    }

    func reloadAfterSiteAccess() async {
        detail = nil
        errorText = nil
        siteAccessMessage = nil
        route = nil
        await loadDetail()
    }

    func retry() async {
        await reloadAfterSiteAccess()
    }

    private func loadDetail() async {
        guard !loading else { return }
        loading = true
        errorText = nil
        siteAccessMessage = nil
        loadGeneration &+= 1
        let generation = loadGeneration
        defer { if generation == loadGeneration { loading = false } }

        do {
            let decoded = try HubStore.shared.decodedPackage(id: subscription.id)
            package = decoded
            let rt = try HubRuntimeManager.shared.runtime(for: decoded)
            runtime = rt
            let idValue = Self.idValue(currentItem.id)
            let rawDetail = try await rt.call("detail", input: ["id": idValue])
            var rawRelated: Any?
            rawRelated = try? await rt.call("related", input: ["id": idValue])
            guard generation == loadGeneration else { return }
            var parsed = HubValueParser.detail(rawDetail, fallback: currentItem, related: rawRelated)
            var item = parsed.item
            if currentItem.isPost || parsed.kind.lowercased() == "post" || item.isPost { item.kind = "post" }
            if item.seriesID == nil { item.seriesID = currentItem.seriesID ?? parsed.seriesID }
            if item.season == nil { item.season = currentItem.season ?? parsed.season }
            parsed.item = item
            parsed.seriesID = item.seriesID
            parsed.season = item.season
            parsed.kind = item.kind
            currentItem = item
            detail = parsed
            HubSiteAccessCenter.shared.clear(sourceID: subscription.id)
            HubLog.write("\(subscription.id) detail id=\(currentItem.id) title=\(item.title) episodes=\(parsed.episodes.count) seasons=\(parsed.seasons.count) related=\(parsed.related.count)")
        } catch {
            guard generation == loadGeneration else { return }
            let parsed = HubSiteAccessSignal.parse(error)
            errorText = parsed.message
            if parsed.needsSiteAccess || HubSiteAccessCenter.shared.issue(for: subscription.id) != nil {
                siteAccessMessage = parsed.message
            }
            HubLog.write("\(subscription.id) detail 失败 id=\(currentItem.id): \(parsed.message)")
        }
    }

    func selectSeason(_ season: HubItem) async {
        guard season.id != currentItem.id, !loading else { return }
        currentItem = season
        detail = nil
        errorText = nil
        siteAccessMessage = nil
        playbackError = nil
        route = nil
        await loadDetail()
    }

    func play(episode: Int, resumeAt: Double = 0) async {
        guard !playbackBusy else { return }
        guard let runtime else {
            playbackError = errorText ?? "源尚未就绪"
            return
        }
        playbackBusy = true
        playbackError = nil
        defer { playbackBusy = false }
        do {
            let idValue = Self.idValue(currentItem.id)
            var input: [String: Any] = ["id": idValue, "ep": episode]
            if let season = currentItem.season ?? detail?.season, season > 0 {
                input["season"] = season
            }
            let raw = try await callPlayback(runtime: runtime, input: input)
            guard let playback = HubValueParser.playback(raw, fallbackTitle: currentItem.title, episode: episode, baseURL: effectiveReferer) else {
                throw SubscriptionError.runtime("未解析到可用播放地址")
            }
            var merged = playback.headers
            let playbackURLLower = playback.videoURL.lowercased()
            let isHLSPlayback = playback.inlinePlaylist != nil || playbackURLLower.contains(".m3u8") || playbackURLLower.contains(".m3u") || playbackURLLower.contains("/hls/")
            // 直链 CDN 往往要求“无 Referer”或源自己声明的 Referer；只有 HLS 回环网关才补站点 Referer 兜底。
            if isHLSPlayback, merged.keys.first(where: { $0.lowercased() == "referer" }) == nil, !effectiveReferer.isEmpty {
                merged["Referer"] = effectiveReferer
            }
            if merged.keys.first(where: { $0.lowercased() == "user-agent" }) == nil {
                merged["User-Agent"] = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
            }
            let selected = display.episodes.first(where: { $0.index == episode }) ?? HubEpisode(index: episode)
            route = HubPlaybackRoute(
                subscription: subscription,
                item: display.item,
                episodes: display.episodes,
                seasons: displaySeasons,
                seasonTitle: currentSeasonLabel,
                selectedEpisode: selected,
                playback: HubPlayback(
                    videoURL: playback.videoURL, streams: playback.streams, headers: merged,
                    title: playback.title, episode: episode, poster: playback.poster,
                    inlinePlaylist: playback.inlinePlaylist,
                    inlineBaseURL: playback.inlineBaseURL ?? (effectiveReferer.isEmpty ? nil : effectiveReferer)
                ),
                referer: effectiveReferer,
                headers: merged,
                sourceName: subscription.name,
                resumeAt: resumeAt
            )
            HubSiteAccessCenter.shared.clear(sourceID: subscription.id)
            HubLog.write("\(subscription.id) playback id=\(currentItem.id) ep=\(episode) url=\(HubLog.safeURL(playback.videoURL))")
        } catch {
            let parsed = HubSiteAccessSignal.parse(error)
            playbackError = parsed.message
            if parsed.needsSiteAccess || HubSiteAccessCenter.shared.issue(for: subscription.id) != nil {
                siteAccessMessage = parsed.message
            }
            HubLog.write("\(subscription.id) playback 失败 id=\(currentItem.id) ep=\(episode): \(parsed.message)")
        }
    }

    private func callPlayback(runtime: HubRuntime, input: [String: Any]) async throws -> Any {
        do {
            return try await runtime.call("playback", input: input)
        } catch {
            if error.localizedDescription.contains("未实现方法") {
                return try await runtime.call("play", input: input)
            }
            throw error
        }
    }

    static func idValue(_ id: String) -> Any {
        if let number = Int64(id), String(number) == id { return NSNumber(value: number) }
        return id
    }
}

public struct HubDetailView: View {
    public let subscription: ImportedSubscription
    public let item: HubItem
    public let referer: String

    @StateObject private var model: HubDetailViewModel
    @StateObject private var favorites = HubFavoritesStore.shared
    @StateObject private var watch = HubWatchStore.shared
    @StateObject private var links = HubSeriesLinkStore.shared
    @StateObject private var siteCenter = HubSiteAccessCenter.shared
    @Environment(\.dismiss) private var dismiss
    @Namespace private var zoomNamespace

    @State private var showSiteAccess = false
    @State private var showLinks = false
    @State private var visibleEpisodeCount = 20
    @State private var coverAspectRatio: CGFloat = HubCoverRatio.fallback

    public init(subscription: ImportedSubscription, item: HubItem, referer: String) {
        self.subscription = subscription
        self.item = item
        self.referer = referer
        _coverAspectRatio = State(initialValue: HubCoverRatio.displayRatio(for: item.cover))
        _model = StateObject(wrappedValue: HubDetailViewModel(subscription: subscription, item: item, referer: referer))
    }

    private var playLabelColor: Color {
        Brand.onAccentControl
    }

    private var isLiked: Bool {
        favorites.isFavorite(subscriptionID: subscription.id, itemID: model.display.item.favoriteKey)
    }

    public var body: some View {
        if model.currentItem.isPost {
            HubPostDetailView(subscription: subscription, item: model.currentItem, referer: referer)
        } else {
            videoBody
        }
    }

    private var videoBody: some View {
        ZStack {
            HubBlurredCoverBackground(
                urlString: model.display.item.cover,
                referer: model.effectiveReferer
            )

            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    headerCard
                    playSection
                    if let error = model.errorText {
                        messageCard(error)
                    }
                    if !model.display.description.isEmpty {
                        sectionCard(title: "简介") {
                            Text(model.display.description)
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                                .lineSpacing(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if shouldShowEpisodes {
                        episodesSection
                    }
                    if !model.display.related.isEmpty {
                        relatedSection
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.sm)
                .padding(.bottom, Space.xxl)
            }
        }
        .navigationTitle(model.currentItem.title)
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showSiteAccess = true
                } label: {
                    Image(systemName: HubCookieJar.shared.hasCookies(sourceID: subscription.id) ? "shield.checkered" : "shield.lefthalf.filled")
                        .foregroundStyle(.primary)
                }
                .accessibilityLabel("站点验证与 Cookie")
            }
        }
        .task(id: model.currentItem.id) {
            await model.start()
        }
        .onChange(of: model.currentItem.id) { _ in
            visibleEpisodeCount = 20
            coverAspectRatio = HubCoverRatio.displayRatio(for: model.display.item.cover)
        }
        .momZoomNavigation(item: $model.route) { route in
            HubPlayerView(route: route)
                .momZoomDestination(id: "hub-player", in: zoomNamespace)
                .momZoomFullScreenChrome()
        }
        .sheet(isPresented: $showSiteAccess) {
            HubSiteAccessPanel(
                subscription: subscription,
                initialMessage: model.siteAccessMessage
            ) {
                Task { await model.reloadAfterSiteAccess() }
            }
        }
        .sheet(isPresented: $showLinks) {
            HubSeriesLinkSheet(subscription: subscription, currentItem: model.display.item) {
                _ = links.revision
            }
        }
        .alert("播放失败", isPresented: Binding(
            get: { model.playbackError != nil },
            set: { if !$0 { model.playbackError = nil } }
        )) {
            Button("好") { model.playbackError = nil }
            if model.siteAccessMessage != nil || siteCenter.issue(for: subscription.id) != nil {
                Button("站点验证与 Cookie") {
                    model.playbackError = nil
                    showSiteAccess = true
                }
            }
        } message: {
            Text(model.playbackError ?? "")
        }
    }

    private var shouldShowEpisodes: Bool {
        !model.display.episodes.isEmpty || model.displaySeasons.count > 1 || !model.loading
    }

    // MARK: 头部（横向自适应封面，标题与标签位于封面下方且不加液态玻璃）

    private var headerCard: some View {
        VStack(spacing: Space.md) {
            HubRemoteImage(
                urlString: model.display.item.cover,
                referer: model.effectiveReferer,
                aspectRatio: coverAspectRatio,
                onImageLoaded: { image in
                    if let ratio = HubCoverRatio.ratio(of: image) {
                        coverAspectRatio = ratio
                    }
                }
            )
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .stroke(Color.white.opacity(0.16), lineWidth: 0.6)
            )
            .shadow(color: Color.black.opacity(0.26), radius: 20, y: 10)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityLabel("封面")

            headerInfo
        }
    }

    private var headerInfo: some View {
        let seasons = model.displaySeasons
        return VStack(alignment: .leading, spacing: 10) {
            Text(model.display.item.title)
                .font(.headline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !model.display.item.cateName.isEmpty
                || !model.display.episodes.isEmpty
                || !model.display.createdAt.isEmpty
                || seasons.count > 1 {
                HStack(spacing: 10) {
                    if !model.display.item.cateName.isEmpty {
                        Text(model.display.item.cateName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                            .lineLimit(1)
                    }
                    if seasons.count > 1 {
                        Label("共 \(seasons.count) 季", systemImage: "square.stack.3d.up")
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(1)
                    }
                    if !model.display.episodes.isEmpty {
                        Label("共 \(model.display.episodes.count) 集", systemImage: "rectangle.stack")
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(1)
                    }
                    if !model.display.createdAt.isEmpty {
                        Text(model.display.createdAt)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }

            if !model.display.item.tags.isEmpty {
                HubTagFlow(tags: model.display.item.tags)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 播放与喜欢（原生液态玻璃、水平居中）

    private var resumeRecord: HubWatchRecord? {
        _ = watch.revision
        return watch.record(sourceID: subscription.id, item: model.display.item)
    }

    private var resumeAvailable: Bool {
        guard let record = resumeRecord, !record.finished, record.position >= 3 else { return false }
        return true
    }

    private var playSection: some View {
        let record = resumeRecord
        let firstEpisode = model.display.episodes.first?.index ?? 1
        let nextSeason = model.nextSeason
        return VStack(spacing: Space.xs) {
            HStack(spacing: 12) {
                Button {
                    if resumeAvailable, let record {
                        Task { await model.play(episode: record.episode, resumeAt: record.position) }
                    } else {
                        Task { await model.play(episode: firstEpisode, resumeAt: 0) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if model.playbackBusy {
                            ProgressView()
                                .controlSize(.small)
                                .tint(playLabelColor)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.subheadline.weight(.bold))
                        }
                        Text(playButtonTitle(resume: resumeAvailable ? record : nil))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(playLabelColor)
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 46)
                    .contentShape(Capsule())
                }
                .buttonStyle(HubPressStyle())
                .modifier(HubGlassCapsule(tint: Brand.accentControl))
                .momZoomCapsuleSource(id: "hub-player", in: zoomNamespace, height: 46)
                .disabled(model.playbackBusy || model.loading)
                .accessibilityLabel(playButtonTitle(resume: resumeAvailable ? record : nil))

                Button {
                    withAnimation(Motion.favorite) {
                        _ = favorites.toggle(subscriptionID: subscription.id, itemID: model.display.item.favoriteKey)
                    }
                } label: {
                    Image(systemName: isLiked ? "heart.fill" : "heart")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(isLiked ? Color.red : Color.primary)
                        .frame(width: 46, height: 46)
                        .contentShape(Circle())
                }
                .buttonStyle(HubPressStyle())
                .modifier(HubGlassCapsule())
                .accessibilityLabel(isLiked ? "取消喜欢" : "喜欢")
                .accessibilityValue(isLiked ? "已喜欢" : "未喜欢")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if model.loading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在加载详情…")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                }
            } else if let record, let nextSeason, record.finished {
                Button {
                    Task { await model.selectSeason(nextSeason) }
                } label: {
                    Label("本季看完，切换到下一季：\(model.seasonLabel(for: nextSeason))", systemImage: "forward.end")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.accentText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(Brand.accent.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.momRowPress)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func playButtonTitle(resume record: HubWatchRecord?) -> String {
        if model.playbackBusy { return "正在解析…" }
        if let record {
            return "继续第 \(record.episode) 集 · \(clock(record.position))"
        }
        return "播放正片"
    }

    private func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%02d:%02d", minutes, secs)
    }

    // MARK: 选集与换季

    private var episodesSection: some View {
        let seasons = model.displaySeasons
        let episodes = model.display.episodes
        let currentSeason = model.currentItem.id
        let nextSeason = model.nextSeason
        let activeRecord = resumeRecord
        let visible = Array(episodes.prefix(visibleEpisodeCount))
        return sectionCard(title: episodes.isEmpty ? "选集" : "选集 · 共 \(episodes.count) 集") {
            VStack(alignment: .leading, spacing: 10) {
                if seasons.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(seasons.enumerated()), id: \.element.id) { index, season in
                                let selected = season.id == currentSeason
                                Button {
                                    Task { await model.selectSeason(season) }
                                } label: {
                                    Text(seasonChipTitle(season, index: index, total: seasons.count))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(selected ? Brand.onAccent : Color.primary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 12)
                                        .frame(height: 32)
                                        .background(selected ? Brand.accent : Color.primary.opacity(0.07), in: Capsule())
                                }
                                .buttonStyle(.momRowPress)
                                .disabled(model.loading)
                                .accessibilityLabel("切换到\(seasonChipTitle(season, index: index, total: seasons.count))")
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                            Button {
                                showLinks = true
                            } label: {
                                Label("关联续作", systemImage: "link.badge.plus")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Brand.accentText)
                                    .padding(.horizontal, 12)
                                    .frame(height: 32)
                                    .background(Brand.accent.opacity(0.10), in: Capsule())
                            }
                            .buttonStyle(.momRowPress)
                        }
                    }
                } else {
                    HStack {
                        Text(model.currentSeasonLabel)
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                        Spacer()
                        Button {
                            showLinks = true
                        } label: {
                            Label("关联续作", systemImage: "link.badge.plus")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Brand.accentText)
                        }
                        .buttonStyle(.momRowPress)
                    }
                }

                if let nextSeason {
                    Button {
                        Task { await model.selectSeason(nextSeason) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "forward.end")
                            Text("下一季：\(seasonChipTitle(nextSeason, index: 0, total: seasons.count))")
                            Spacer()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.accentText)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(Brand.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.momRowPress)
                    .disabled(model.loading)
                }

                if episodes.isEmpty && model.loading {
                    Text("正在加载分集…")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                } else if !episodes.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                        ForEach(visible) { episode in
                            let isActive = activeRecord?.episode == episode.index
                            Button {
                                Task { await model.play(episode: episode.index, resumeAt: 0) }
                            } label: {
                                Text(episodeSlotLabel(episode))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isActive ? Brand.accentText : Color.primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                    .padding(.horizontal, 3)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 34)
                                    .background(
                                        isActive ? Brand.accent.opacity(0.20) : Color.primary.opacity(0.07),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                            }
                            .buttonStyle(.momRowPress)
                            .disabled(model.playbackBusy)
                            .accessibilityLabel(episodeAccessibilityLabel(episode))
                            .accessibilityAddTraits(isActive ? .isSelected : [])
                        }
                    }
                    if visible.count < episodes.count {
                        Button {
                            visibleEpisodeCount = min(episodes.count, visibleEpisodeCount + 20)
                        } label: {
                            Text("加载更多（还有 \(episodes.count - visible.count) 集）")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Brand.accentText)
                                .frame(maxWidth: .infinity)
                                .frame(height: 36)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        .buttonStyle(.momRowPress)
                        .accessibilityLabel("加载更多剧集，还有 \(episodes.count - visible.count) 集")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func seasonChipTitle(_ item: HubItem, index: Int, total: Int) -> String {
        if let season = item.season, season > 0 { return "第 \(season) 季" }
        if total > 1 { return item.title.isEmpty ? "第 \(index + 1) 季" : item.title }
        return "第 1 季"
    }

    private func episodeSlotLabel(_ episode: HubEpisode) -> String {
        episode.hasCustomTitle ? episode.compactTitle : "第 \(episode.index) 集"
    }

    private func episodeAccessibilityLabel(_ episode: HubEpisode) -> String {
        episode.hasCustomTitle ? "第 \(episode.index) 集，\(episode.displayTitle)" : episode.displayTitle
    }

    private var relatedSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Text("相关推荐")
                .font(.headline)
                .foregroundStyle(.primary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Space.sm) {
                    ForEach(model.display.related.prefix(12), id: \.uid) { related in
                        NavigationLink {
                            HubDetailView(subscription: subscription, item: related, referer: model.effectiveReferer)
                                .momZoomDestination(id: "hub-related-\(related.uid)", in: zoomNamespace)
                        } label: {
                            HubItemCard(
                                item: related,
                                referer: model.effectiveReferer,
                                cornerRadius: 14,
                                coverWidth: 142,
                                zoomID: "hub-related-\(related.uid)",
                                zoomNamespace: zoomNamespace
                            )
                            .frame(width: 142, alignment: .topLeading)
                        }
                        .buttonStyle(.momRowPress)
                    }
                }
            }
        }
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func messageCard(_ text: String) -> some View {
        let needsAccess = model.siteAccessMessage != nil || siteCenter.issue(for: subscription.id) != nil
        return GlassCard(radius: Radius.row, padding: Space.sm) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(StateColor.warningText)
                    Text(text)
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    if needsAccess {
                        Button {
                            showSiteAccess = true
                        } label: {
                            Label("站点验证与 Cookie", systemImage: "shield.lefthalf.filled")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    Button {
                        Task { await model.retry() }
                    } label: {
                        Text("重试")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }
}

// MARK: - 封面高斯模糊背景

public struct HubBlurredCoverBackground: View {
    let urlString: String
    let referer: String
    @Environment(\.colorScheme) private var scheme
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?

    public init(urlString: String, referer: String) {
        self.urlString = urlString
        self.referer = referer
    }

    public var body: some View {
        GeometryReader { proxy in
            ZStack {
                DetailBackground()

                if let image, !privacyMode {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .blur(radius: 44)
                        .scaleEffect(1.10)
                }

                Rectangle()
                    .fill(Color(uiColor: .systemBackground))
                    .opacity(scheme == .dark ? 0.52 : 0.64)

                Rectangle()
                    .fill(.ultraThinMaterial)
                    .opacity(0.22)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: urlString + "|" + referer) {
            guard !urlString.isEmpty else {
                image = nil
                return
            }
            if let cached = HubImageLoader.shared.cachedImage(for: urlString) {
                image = cached
                return
            }
            image = await HubImageLoader.shared.loadImage(urlString: urlString, referer: referer)
        }
    }
}