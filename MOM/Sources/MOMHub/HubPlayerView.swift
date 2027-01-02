import SwiftUI
import MOMDesign
import MOMPlayer

/// hub 通用播放器外壳：所有 JSON 源都通过公共 WMPlayer 播放。
/// 支持分集播放计划、分集标题、按季续播、选集面板内换季和手动关联续作。
struct HubPlayerView: View {
    let route: HubPlaybackRoute

    @Environment(\.dismiss) private var dismiss
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @StateObject private var watch = HubWatchStore.shared
    @StateObject private var linkStore = HubSeriesLinkStore.shared

    @State private var currentItem: HubItem
    @State private var episodes: [HubEpisode]
    @State private var seasons: [HubItem]
    @State private var prefetchedPlayback: [Int: HubPlayback]
    @State private var startEpisode: Int
    @State private var startResumeAt: Double
    @State private var activeEpisode: Int
    @State private var playerToken = UUID()
    @State private var requestedEpisode: Int?
    @State private var showEpisodePanel = false
    @State private var showNextSeasonPrompt = false
    @State private var switchingSeason = false
    @State private var seasonError: String?

    init(route: HubPlaybackRoute) {
        self.route = route
        _currentItem = State(initialValue: route.item)
        _episodes = State(initialValue: route.episodes)
        _seasons = State(initialValue: route.seasons)
        _prefetchedPlayback = State(initialValue: [route.selectedEpisode.index: route.playback])
        _startEpisode = State(initialValue: route.selectedEpisode.index)
        _startResumeAt = State(initialValue: max(0, route.resumeAt))
        _activeEpisode = State(initialValue: route.selectedEpisode.index)
    }

    private var seasonLabel: String {
        if let number = currentItem.season, number > 0 { return "第 \(number) 季" }
        if seasons.count > 1 { return currentItem.title }
        return route.seasonTitle.isEmpty ? "第 1 季" : route.seasonTitle
    }

    private var nextSeason: HubItem? {
        guard seasons.count > 1,
              let index = seasons.firstIndex(where: { $0.id == currentItem.id }),
              index + 1 < seasons.count else { return nil }
        return seasons[index + 1]
    }

    var body: some View {
        ZStack {
            MOMPlayerView(
                title: currentItem.title,
                episode: max(startEpisode, 1),
                totalEpisodes: max(episodes.count, 1),
                autoNext: episodes.count > 1,
                autoplay: true,
                showsCloseButton: true,
                closeSymbol: "xmark",
                resumeAt: startResumeAt,
                privacyMode: privacyMode,
                load: { episode in
                    try await makePlan(episode: episode)
                },
                failureMapper: { error, status in
                    MOMPlayerFailure.generic(error, status: status)
                },
                onProgress: { episode, seconds in
                    activeEpisode = episode
                    watch.update(
                        sourceID: route.subscription.id,
                        item: currentItem,
                        seasonTitle: seasonLabel,
                        episode: episode,
                        position: seconds
                    )
                },
                onFinished: {
                    let finishedEpisode = activeEpisode
                    watch.markFinished(
                        sourceID: route.subscription.id,
                        item: currentItem,
                        seasonTitle: seasonLabel,
                        episode: finishedEpisode
                    )
                    if nextSeason != nil {
                        showNextSeasonPrompt = true
                    }
                },
                onRequestEpisodes: {
                    syncSeasonsFromStore()
                    showEpisodePanel = true
                },
                requestedEpisode: $requestedEpisode
            )
            .id(playerToken)

            if switchingSeason {
                ZStack {
                    Color.black.opacity(0.56).ignoresSafeArea()
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(.white)
                        Text("正在切换分季…")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                }
            }

            if let seasonError {
                VStack {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                        Text(seasonError)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        Button("关闭") { self.seasonError = nil }
                            .font(.caption.weight(.semibold))
                    }
                    .font(.caption)
                    .foregroundStyle(StateColor.warningText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 16)
                    .padding(.top, 60)
                    Spacer()
                }
            }

            if showNextSeasonPrompt, let next = nextSeason {
                ZStack {
                    Color.black.opacity(0.56).ignoresSafeArea()
                    VStack(spacing: 14) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.largeTitle.weight(.semibold))
                            .foregroundStyle(Brand.accent)
                        Text("本季已播完")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                        Text("下一季：\(seasonLabel(for: next))")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                        Button {
                            showNextSeasonPrompt = false
                            Task { await switchSeason(to: next) }
                        } label: {
                            Label("播放下一季", systemImage: "forward.end.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Brand.onAccentControl)
                                .frame(width: 220, height: 44)
                                .background(Brand.accentControl, in: Capsule())
                        }
                        .buttonStyle(.momRowPress)
                        Button("返回详情") {
                            showNextSeasonPrompt = false
                            dismiss()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .padding(.horizontal, 18)
                        .frame(height: 38)
                        .background(Color.white.opacity(0.14), in: Capsule())
                    }
                    .padding(24)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .padding(.horizontal, 28)
                }
            }
        }
        .statusBar(hidden: true)
        .sheet(isPresented: $showEpisodePanel) {
            HubEpisodePanelView(
                subscription: route.subscription,
                currentItem: currentItem,
                seasons: seasons,
                episodes: episodes,
                activeEpisode: activeEpisode,
                seasonLabel: seasonLabel,
                watchRecord: watch.record(sourceID: route.subscription.id, item: currentItem),
                nextSeason: nextSeason,
                onSelectEpisode: { episode in
                    showEpisodePanel = false
                    activeEpisode = episode
                    requestedEpisode = episode
                },
                onSelectSeason: { season in
                    showEpisodePanel = false
                    Task { await switchSeason(to: season) }
                },
                onLinksChanged: {
                    syncSeasonsFromStore()
                },
                onRetryCurrent: {
                    requestedEpisode = activeEpisode
                }
            )
        }
        .onAppear {
            syncSeasonsFromStore()
        }
    }

    // MARK: - 播放计划

    @MainActor
    private func makePlan(episode: Int) async throws -> MOMPlayerPlan {
        let targetEpisode = episodes.first(where: { $0.index == episode }) ?? HubEpisode(index: episode)
        let package = try HubStore.shared.decodedPackage(id: route.subscription.id)
        let cookieScope = HubCookieScope(package: package)
        var playback: HubPlayback
        if let cached = prefetchedPlayback[episode] {
            playback = cached
        } else {
            let runtime = try HubRuntimeManager.shared.runtime(for: package)
            var input: [String: Any] = ["id": Self.idValue(currentItem.id), "ep": episode]
            if let season = currentItem.season, season > 0 {
                input["season"] = season
            }
            var raw: Any
            do {
                raw = try await runtime.call("playback", input: input)
            } catch {
                if error.localizedDescription.contains("未实现方法") {
                    raw = try await runtime.call("play", input: input)
                } else {
                    let parsed = HubSiteAccessSignal.parse(error)
                    seasonError = parsed.message
                    throw error
                }
            }
            guard let parsedPlayback = HubValueParser.playback(raw, fallbackTitle: currentItem.title, episode: episode, baseURL: route.referer) else {
                throw NSError(domain: "MOM.Hub", code: 422, userInfo: [NSLocalizedDescriptionKey: "未解析到可用播放地址"])
            }
            playback = parsedPlayback
            prefetchedPlayback[episode] = playback
        }

        var merged = playback.headers
        let lower = playback.videoURL.lowercased()
        let isHLSPlayback = playback.inlinePlaylist != nil || lower.contains(".m3u8") || lower.contains(".m3u") || lower.contains("/hls/")
        if isHLSPlayback, merged.keys.first(where: { $0.lowercased() == "referer" }) == nil, !route.referer.isEmpty {
            merged["Referer"] = route.referer
        }
        if merged.keys.first(where: { $0.lowercased() == "user-agent" }) == nil {
            merged["User-Agent"] = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"
        }

        var sources: [MOMPlayerSource] = []
        if let inline = playback.inlinePlaylist, !inline.isEmpty {
            // 源直接返回内联 #EXTM3U（无远程清单 URL）：交给本地网关内存改写，分片/密钥仍按授权域注入 Cookie。
            let baseText = playback.inlineBaseURL ?? route.referer
            let base = URL(string: baseText) ?? URL(string: "https://\(URL(string: route.referer)?.host ?? "localhost")/")
            let lease = await Task.detached(priority: .userInitiated) {
                HubHLSGateway.shared.lease(inlinePlaylist: inline, baseURL: base, headers: merged, sourceID: route.subscription.id)
            }.value
            if let lease {
                HubLog.write("播放 HLS 内联清单 host=\(base?.host ?? "-") token=\(lease.token.prefix(6)) ep=\(episode)")
                sources.append(
                    MOMPlayerSource(
                        id: lease.token,
                        url: lease.url,
                        subtitleTitle: targetEpisode.displayTitle,
                        label: "hub · HLS"
                    )
                )
            }
        }
        var didPrewarmHLS = false
        for candidate in (playback.inlinePlaylist == nil ? Array(playback.candidates.prefix(8)) : []) {
            guard let remote = URL(string: candidate.url) else { continue }
            let candidateLower = candidate.url.lowercased()
            let hls = candidateLower.contains(".m3u8") || candidateLower.contains(".m3u") || candidateLower.contains("/hls/")
            if hls {
                let shouldPrewarm = !didPrewarmHLS
                didPrewarmHLS = true
                let lease = await Task.detached(priority: .userInitiated) {
                    HubHLSGateway.shared.lease(for: remote, headers: merged, sourceID: route.subscription.id, prewarm: shouldPrewarm)
                }.value
                guard let lease else { continue }
                HubLog.write("播放 HLS host=\(remote.host ?? "-") token=\(lease.token.prefix(6)) ep=\(episode)")
                sources.append(
                    MOMPlayerSource(
                        id: lease.token,
                        url: lease.url,
                        subtitleTitle: targetEpisode.displayTitle,
                        label: candidate.label == "main" ? "hub · HLS" : "hub · HLS \(candidate.label)"
                    )
                )
            } else {
                var directHeaders = merged
                if cookieScope.isAuthorized(remote) {
                    let explicitCookie = directHeaders.first(where: { $0.key.lowercased() == "cookie" })?.value
                    let cookie = HubCookieJar.shared.cookieHeader(sourceID: route.subscription.id, url: remote, explicit: explicitCookie)
                    directHeaders = directHeaders.filter { $0.key.lowercased() != "cookie" }
                    if !cookie.isEmpty { directHeaders["Cookie"] = cookie }
                }
                HubLog.write("播放直链 host=\(remote.host ?? "-") ep=\(episode)")
                sources.append(
                    MOMPlayerSource(
                        id: remote.absoluteString,
                        url: remote,
                        headers: directHeaders,
                        subtitleTitle: targetEpisode.displayTitle,
                        label: candidate.label == "main" ? "hub · 直链" : "hub · 直链 \(candidate.label)",
                        fastStart: true
                    )
                )
            }
        }
        guard !sources.isEmpty else {
            throw NSError(domain: "MOM.Hub", code: 422, userInfo: [NSLocalizedDescriptionKey: "播放地址无法解析或网关启动失败"])
        }
        let title = targetEpisode.hasCustomTitle ? "\(currentItem.title) · \(targetEpisode.displayTitle)" : currentItem.title
        return MOMPlayerPlan(
            episode: episode,
            totalEpisodes: max(episodes.count, 1),
            title: title,
            subtitle: "\(route.sourceName) · \(seasonLabel) · \(targetEpisode.displayTitle)",
            sources: sources
        )
    }

    // MARK: - 分季切换

    @MainActor
    private func switchSeason(to season: HubItem) async {
        guard !switchingSeason, season.id != currentItem.id else { return }
        switchingSeason = true
        seasonError = nil
        defer { switchingSeason = false }
        do {
            let package = try HubStore.shared.decodedPackage(id: route.subscription.id)
            let runtime = try HubRuntimeManager.shared.runtime(for: package)
            let raw = try await runtime.call("detail", input: ["id": Self.idValue(season.id)])
            var rawRelated: Any?
            rawRelated = try? await runtime.call("related", input: ["id": Self.idValue(season.id)])
            var parsed = HubValueParser.detail(raw, fallback: season, related: rawRelated)
            var item = parsed.item
            if item.seriesID == nil { item.seriesID = season.seriesID ?? currentItem.seriesID }
            if item.season == nil { item.season = season.season }
            parsed.item = item
            currentItem = item
            episodes = parsed.episodes

            var mergedSeasons = parsed.seasons
            if !mergedSeasons.contains(where: { $0.id == item.id }) { mergedSeasons.insert(item, at: 0) }
            for existing in seasons where !mergedSeasons.contains(where: { $0.id == existing.id }) {
                mergedSeasons.append(existing)
            }
            for member in linkStore.members(sourceID: route.subscription.id, itemID: item.id) where !mergedSeasons.contains(where: { $0.id == member.itemID }) {
                mergedSeasons.append(member.hubItem)
            }
            if mergedSeasons.count > 1, mergedSeasons.allSatisfy({ ($0.season ?? 0) > 0 }) {
                mergedSeasons.sort { ($0.season ?? 0) < ($1.season ?? 0) }
            }
            seasons = mergedSeasons

            let resume = watch.resume(sourceID: route.subscription.id, item: item)
            let firstEpisode = parsed.episodes.first?.index ?? 1
            activeEpisode = resume?.episode ?? firstEpisode
            startEpisode = resume?.episode ?? firstEpisode
            startResumeAt = resume?.position ?? 0
            prefetchedPlayback = [:]
            showNextSeasonPrompt = false
            playerToken = UUID()
        } catch {
            let parsed = HubSiteAccessSignal.parse(error)
            seasonError = parsed.message
        }
    }

    private func syncSeasonsFromStore() {
        var merged = seasons
        for member in linkStore.members(sourceID: route.subscription.id, itemID: currentItem.id) {
            if !merged.contains(where: { $0.id == member.itemID }) {
                merged.append(member.hubItem)
            }
        }
        if !merged.contains(where: { $0.id == currentItem.id }) {
            merged.insert(currentItem, at: 0)
        }
        if merged.count > 1, merged.allSatisfy({ ($0.season ?? 0) > 0 }) {
            merged.sort { ($0.season ?? 0) < ($1.season ?? 0) }
        }
        seasons = merged
    }

    private func seasonLabel(for item: HubItem) -> String {
        if let season = item.season, season > 0 { return "第 \(season) 季" }
        if seasons.count > 1 { return item.title }
        return "第 1 季"
    }

    private static func idValue(_ id: String) -> Any {
        if let number = Int64(id), String(number) == id { return NSNumber(value: number) }
        return id
    }
}

// MARK: - 播放器内选集面板

private struct HubEpisodePanelView: View {
    let subscription: ImportedSubscription
    let currentItem: HubItem
    let seasons: [HubItem]
    let episodes: [HubEpisode]
    let activeEpisode: Int
    let seasonLabel: String
    let watchRecord: HubWatchRecord?
    let nextSeason: HubItem?
    let onSelectEpisode: (Int) -> Void
    let onSelectSeason: (HubItem) -> Void
    let onLinksChanged: () -> Void
    let onRetryCurrent: () -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var links = HubSeriesLinkStore.shared
    @State private var showLinks = false
    @State private var showSiteAccess = false

    /// 展示时实时合并手动关联的续作，链接变化后当前面板立即刷新。
    private var localSeasons: [HubItem] {
        _ = links.revision
        var list = seasons
        if !list.contains(where: { $0.id == currentItem.id }) { list.insert(currentItem, at: 0) }
        for member in links.members(sourceID: subscription.id, itemID: currentItem.id) where !list.contains(where: { $0.id == member.itemID }) {
            list.append(member.hubItem)
        }
        var seen = Set<String>()
        list = list.filter { seen.insert($0.id).inserted }
        if list.count > 1, list.allSatisfy({ ($0.season ?? 0) > 0 }) {
            list.sort { ($0.season ?? 0) < ($1.season ?? 0) }
        }
        return list
    }

    private var resolvedNextSeason: HubItem? {
        let list = localSeasons
        guard list.count > 1, let index = list.firstIndex(where: { $0.id == currentItem.id }), index + 1 < list.count else { return nil }
        return list[index + 1]
    }

    private var nextSeasonLabel: String {
        guard let next = resolvedNextSeason else { return "" }
        if let season = next.season, season > 0 { return "第 \(season) 季" }
        return localSeasons.count > 1 ? next.title : "第 1 季"
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    summaryCard
                    seasonsCard
                    episodesCard
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("选集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showSiteAccess = true
                    } label: {
                        Image(systemName: "shield.lefthalf.filled")
                    }
                    .accessibilityLabel("站点验证与 Cookie")
                }
            }
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: $showLinks) {
            HubSeriesLinkSheet(subscription: subscription, currentItem: currentItem) {
                onLinksChanged()
            }
        }
        .sheet(isPresented: $showSiteAccess) {
            HubSiteAccessPanel(subscription: subscription) {
                onRetryCurrent()
            }
        }
    }

    private var summaryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(currentItem.title)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(2)
            HStack(spacing: 8) {
                Text(seasonLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.accentText)
                Text("共 \(episodes.count) 集")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let watchRecord {
                    Text(watchRecord.finished ? "已看完本季" : "看到第 \(watchRecord.episode) 集")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var seasonsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("分季")
                    .font(.headline)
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
            if localSeasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(localSeasons.enumerated()), id: \.element.id) { index, season in
                            let selected = season.id == currentItem.id
                            Button {
                                onSelectSeason(season)
                            } label: {
                                Text(seasonChipTitle(season, index: index))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(selected ? Brand.onAccent : Color.primary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 12)
                                    .frame(height: 32)
                                    .background(selected ? Brand.accent : Color.primary.opacity(0.08), in: Capsule())
                            }
                            .buttonStyle(.momRowPress)
                            .accessibilityLabel("切换到\(seasonChipTitle(season, index: index))")
                        }
                    }
                }
            } else {
                Text("当前源未声明其它分季，可通过「关联续作」手动关联同源续季。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let resolvedNextSeason {
                Button {
                    onSelectSeason(resolvedNextSeason)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "forward.end")
                        Text("下一季：\(nextSeasonLabel)")
                        Spacer()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.accentText)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(Brand.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.momRowPress)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var episodesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("分集 · \(episodes.count) 集")
                .font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 8)], spacing: 8) {
                ForEach(episodes) { episode in
                    let isActive = episode.index == activeEpisode
                    let isWatched = watchRecord?.episode == episode.index
                    Button {
                        onSelectEpisode(episode.index)
                    } label: {
                        VStack(spacing: 2) {
                            Text(episodeTitle(episode))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(isActive ? Brand.accentText : Color.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            if isWatched, let watchRecord, !watchRecord.finished, watchRecord.position >= 3 {
                                Text("看到 \(clock(watchRecord.position))")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(TextColor.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 3)
                        .frame(maxWidth: .infinity)
                        .frame(height: isWatched ? 42 : 34)
                        .background(
                            isActive ? Brand.accent.opacity(0.20) : Color.primary.opacity(0.07),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                    }
                    .buttonStyle(.momRowPress)
                    .accessibilityLabel(episodeAccessibilityLabel(episode))
                    .accessibilityAddTraits(isActive ? .isSelected : [])
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func seasonChipTitle(_ item: HubItem, index: Int) -> String {
        if let season = item.season, season > 0 { return "第 \(season) 季" }
        if localSeasons.count > 1 { return item.title.isEmpty ? "第 \(index + 1) 季" : item.title }
        return "第 1 季"
    }

    private func episodeTitle(_ episode: HubEpisode) -> String {
        episode.hasCustomTitle ? episode.compactTitle : "第 \(episode.index) 集"
    }

    private func episodeAccessibilityLabel(_ episode: HubEpisode) -> String {
        episode.hasCustomTitle ? "第 \(episode.index) 集，\(episode.displayTitle)" : episode.displayTitle
    }

    private func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let minutes = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", minutes, secs)
    }
}

extension HubLog {
    static func safeURL(_ text: String) -> String {
        guard let url = URL(string: text), let host = url.host else { return "-" }
        return "\(url.scheme ?? "?")://\(host)\(url.pathExtension.isEmpty ? "" : "/…." + url.pathExtension)"
    }
}