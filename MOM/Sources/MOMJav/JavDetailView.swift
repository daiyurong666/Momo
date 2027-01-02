import SwiftUI
import UIKit
import MOMBuyGua
import MOMCloud
import MOMDesign
import MOMGate
import MOMPlayer
import MOMPikPak
import MOMPeach

// MARK: - 播放请求

struct JavPlaybackRequest: Identifiable {
    let id = UUID()
    let item: JavItem
    let streams: [JavStream]
}

// MARK: - 详情模型

@MainActor
final class JavDetailModel: ObservableObject {
    @Published var item: JavItem
    @Published var isLoading: Bool = false
    @Published var isResolving: Bool = false
    @Published var errorMessage: String?
    @Published var playbackError: String?
    @Published var gateHost: String?
    @Published var playback: JavPlaybackRequest?
    /// 115 云播独立按钮的错误提示：与正片播放错误彻底隔离，避免失败时误标主播放源。
    @Published var cloud115Error: String?
    @Published var playbackSource: JavPlaybackSource = JavPlaybackSource.defaultSource
    @Published var streamsBySource: [JavPlaybackSource: [JavStream]] = [:]
    @Published var sourceErrors: [JavPlaybackSource: String] = [:]
    @Published var loadingSources: Set<JavPlaybackSource> = []
    /// 正在后台探测真实清晰度的播放源（不阻塞起播）。
    @Published var probingQualitySources: Set<JavPlaybackSource> = []
    @Published var sourceProgress: [JavPlaybackSource: String] = [:]
    /// 115 云播独立按钮的实时解析状态：阶段文本、真实百分比、开始时间。
    @Published var cloud115Stage: String = ""
    @Published var cloud115Percent: Double = 0
    @Published var cloud115StartedAt: Date?
    @Published var isCloud115Running: Bool = false
    /// PikPak 独立按钮状态：用户点击后才解析，不参与内置四源自动探测与选源。
    @Published var pikPakStage: String = ""
    @Published var pikPakError: String?
    @Published var isPikPakRunning: Bool = false
    /// javcosmos 源站详情（LTX精选专用，不走 JAV 内置四源）。
    @Published var javcosmosDetail: JavJavcosmosDetail?
    /// javcosmos 源站磁力 / ed2k（含主推 owner 与普通磁力列表）。
    @Published var javcosmosMagnets: JavJavcosmosMagnets?
    @Published var javcosmosLinkError: String?
    /// 进入详情后是否已完成四源自动探测选源；用户手动选源后同样置为 true，避免被后台结果覆盖。
    @Published private(set) var didAutoSelectSource = false
    /// 首轮四源探测进行中：播放按钮暂不可点，文案显示探测状态。
    @Published private(set) var isAutoDetecting = false

    private var didLoad = false
    private var cloud115PrefetchTask: Task<Void, Never>?

    init(item: JavItem) {
        self.item = item
    }

    func playbackLabel(_ source: JavPlaybackSource) -> String {
        return source.displayName
    }

    /// 正片主按钮永远只使用内置线路；115 云播不能进入 playbackSource。
    private var primaryPlaybackSource: JavPlaybackSource {
        playbackSource == .cloud115 ? JavPlaybackSource.defaultSource : playbackSource
    }

    var activeStreams: [JavStream] {
        streamsBySource[primaryPlaybackSource] ?? []
    }

    var isLoadingActiveSource: Bool {
        loadingSources.contains(primaryPlaybackSource)
    }

    var activeSourceError: String? {
        sourceErrors[primaryPlaybackSource]
    }

    func load(force: Bool = false) async {
        guard !didLoad || force else { return }
        didLoad = true
        isLoading = true
        errorMessage = nil
        gateHost = nil
        playbackError = nil
        if force {
            cloud115PrefetchTask?.cancel()
            cloud115PrefetchTask = nil
            streamsBySource = [:]
            sourceErrors = [:]
            loadingSources = []
            sourceProgress = [:]
            item.streams = []
            didAutoSelectSource = false
            isAutoDetecting = false
            playbackSource = JavPlaybackSource.defaultSource
            cloud115Error = nil
            cloud115Stage = ""
            cloud115Percent = 0
            cloud115StartedAt = nil
            isCloud115Running = false
            pikPakStage = ""
            pikPakError = nil
            isPikPakRunning = false
            javcosmosDetail = nil
            javcosmosMagnets = nil
            javcosmosLinkError = nil
        }
        if item.prefersLocalJavPlayback {
            await loadJavcosmosDetail(force: force)
            return
        }
        // 本机模式：列表/搜索卡片已带番号时立即并行解析播放源，不等详情 HTML；
        // 云模式：先拿 JavRanking 主元数据（source=metadata，通常 1–2 秒），再并行请求四个单源解析，
        // 这样 JavPlayPro 返回即可点播放，不会被 123AV 浏览器解析拖住。
        if !item.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           (!MOMCloudConfig.isEnabled || item.prefersLocalJavPlayback) {
            launchBaseResolutions()
            launchCloud115PrefetchIfPossible()
        }
        MOMRuntimeLog.log("[Jav] 打开详情 source=\(item.source.rawValue) code=\(item.code) id=\(item.identifier) cloud=\(MOMCloudConfig.isEnabled)")
        do {
            let resolved = try await JavService.shared.detail(for: item)
            item = resolved
            item.streams = []
            syncActiveStreams()
            MOMRuntimeLog.log("[Jav] 详情元数据成功 code=\(resolved.code) cloud=\(MOMCloudConfig.isEnabled)")
            launchBaseResolutions()
            launchCloud115PrefetchIfPossible()
        } catch is CancellationError {
            isLoading = false
            return
        } catch {
            MOMRuntimeLog.log("[Jav] 详情读取失败 code=\(item.code) error=\(error.localizedDescription)")
            capture(error)
            // 详情 HTML 被拦截时仍可凭列表番号解析内置四源；PikPak/115 云播由用户点击独立按钮再按磁力解析。
            launchBaseResolutions()
            launchCloud115PrefetchIfPossible()
        }
        isLoading = false
    }

    // MARK: - javcosmos LTX 源站详情 / 磁力 ed2k / 源站 HLS

    /// LTX精选详情：本机读取 javcosmos 作品详情与磁力/ed2k，再准备源站 HLS 线路。
    /// 不调用 JavService 的 JavRanking 详情、JAV 内置四源或云端解析，详情页不显示线路按钮。
    private func loadJavcosmosDetail(force: Bool) async {
        guard let workID = item.javcosmosWorkID else {
            isLoading = false
            errorMessage = "无法识别 javcosmos 作品 ID"
            return
        }
        playbackSource = .javPlayPro
        isAutoDetecting = false
        loadingSources.insert(.javPlayPro)
        sourceErrors.removeValue(forKey: .javPlayPro)
        sourceProgress[.javPlayPro] = "正在连接 javcosmos 源站线路…"
        defer {
            loadingSources.remove(.javPlayPro)
            sourceProgress.removeValue(forKey: .javPlayPro)
        }
        let codeForPlayback = item.code
        let titleForDetail = item.title
        // 详情 / 磁力 与源站播放准备并行：详情页打开即预取线路，点击播放无需再等会话与清单。
        let workTask = Task {
            try await JavJavcosmosSource.loadWork(workID: workID, fallbackCode: codeForPlayback, fallbackTitle: titleForDetail)
        }
        let playbackTask = Task {
            try await JavJavcosmosSource.fetchPlayback(workID: workID, code: codeForPlayback)
        }
        do {
            let work = try await workTask.value
            let detail = work.detail
            if !detail.title.isEmpty { item.title = detail.title }
            if !detail.code.isEmpty { item.code = detail.code }
            if !detail.releaseDate.isEmpty { item.releaseDate = detail.releaseDate }
            if detail.score > 0 { item.score = String(format: "%.1f", detail.score) }
            if !detail.actresses.isEmpty { item.actors = detail.actresses }
            if !detail.stills.isEmpty { item.stills = detail.stills }
            if item.coverURLString.isEmpty, !detail.coverURL.isEmpty { item.coverURLString = detail.coverURL }
            if !detail.detailURL.isEmpty { item.detailURLString = detail.detailURL }
            item.detailLoaded = true
            item.previewOnly = true

            javcosmosDetail = detail
            javcosmosMagnets = work.magnets
            javcosmosLinkError = work.linkError
            item.magnets = work.magnets.resources.map(\.link)
            var tagsByLink = item.magnetTags ?? [:]
            for resource in work.magnets.resources {
                tagsByLink[resource.link] = resource.tags.isEmpty ? [resource.kindLabel] : resource.tags
            }
            item.magnetTags = tagsByLink
            MOMRuntimeLog.log("[JavJavcosmos] 源站详情成功 workID=\(workID) code=\(item.code) stills=\(detail.stills.count) magnets=\(work.magnets.magnetCount) ed2k=\(work.magnets.ed2kCount) linkError=\(work.linkError ?? "-")")
        } catch {
            errorMessage = error.localizedDescription
            MOMRuntimeLog.log("[JavJavcosmos] 源站详情失败 workID=\(workID) error=\(error.localizedDescription)")
        }
        isLoading = false
        do {
            let streams = try await playbackTask.value
            guard !streams.isEmpty else { throw JavJavcosmosError.noPlayback("javcosmos 源站未返回可用线路") }
            streamsBySource[.javPlayPro] = streams
            item.streams = streams
            item.previewOnly = false
            didAutoSelectSource = true
            playbackError = nil
            prewarmGateway(streams, source: .javPlayPro)
            MOMRuntimeLog.log("[JavJavcosmos] 源站线路就绪 workID=\(workID) streams=\(streams.count) quality=\(streams.first?.quality ?? "-")")
        } catch {
            sourceErrors[.javPlayPro] = error.localizedDescription
            playbackError = error.localizedDescription
            MOMRuntimeLog.log("[JavJavcosmos] 源站线路失败 workID=\(workID) error=\(error.localizedDescription)")
        }
    }

    private func loadJavcosmosPlayback(force: Bool) async {
        guard let workID = item.javcosmosWorkID else { return }
        if !force, let existing = streamsBySource[.javPlayPro], !existing.isEmpty { return }
        if loadingSources.contains(.javPlayPro) { return }
        if force {
            streamsBySource.removeValue(forKey: .javPlayPro)
            item.streams = []
            playbackError = nil
        }
        loadingSources.insert(.javPlayPro)
        sourceErrors.removeValue(forKey: .javPlayPro)
        sourceProgress[.javPlayPro] = "正在连接 javcosmos 源站线路…"
        playbackSource = .javPlayPro
        defer {
            loadingSources.remove(.javPlayPro)
            sourceProgress.removeValue(forKey: .javPlayPro)
        }
        do {
            let streams = try await JavJavcosmosSource.fetchPlayback(workID: workID, code: item.code)
            guard !streams.isEmpty else { throw JavJavcosmosError.noPlayback("javcosmos 源站未返回可用线路") }
            streamsBySource[.javPlayPro] = streams
            item.streams = streams
            item.previewOnly = false
            didAutoSelectSource = true
            playbackError = nil
            prewarmGateway(streams, source: .javPlayPro)
            MOMRuntimeLog.log("[JavJavcosmos] 源站线路就绪 workID=\(workID) streams=\(streams.count) quality=\(streams.first?.quality ?? "-")")
        } catch {
            sourceErrors[.javPlayPro] = error.localizedDescription
            playbackError = error.localizedDescription
            MOMRuntimeLog.log("[JavJavcosmos] 源站线路失败 workID=\(workID) error=\(error.localizedDescription)")
        }
    }

    /// 开启 MOM-Cloud 时四个播放源（JavPlayPro / 123AV / JavDay / Jable）均由云端解析；本机模式同样启动四条线路。
    private func launchBaseResolutions() {
        launchResolution(for: .javPlayPro)
        launchResolution(for: .av123)
        launchResolution(for: .javDay)
        launchResolution(for: .jable)
    }

    func launchResolution(for source: JavPlaybackSource) {
        guard source != .pikPak, source != .cloud115 else { return }
        guard streamsBySource[source] == nil, !loadingSources.contains(source) else { return }
        if !didAutoSelectSource { isAutoDetecting = true }
        Task { [weak self] in
            await self?.loadPlaybackSource(source, force: false)
        }
    }

    /// 详情页打开即后台预取 115 云播（任务定位 → 直链 → 首块/尾块预热）。
    /// 用户阅读详情后点击「115 云播」时直接命中已就绪线路与分块缓存，点击到起播不再重新解析。
    func launchCloud115PrefetchIfPossible() {
        guard cloud115PrefetchTask == nil else { return }
        guard streamsBySource[.cloud115] == nil, !loadingSources.contains(.cloud115) else { return }
        guard !item.magnets.isEmpty,
              Peach115CloudMagnet.preferred(from: item.magnets, tagsByLink: item.magnetTags ?? [:]) != nil,
              !Peach115AccountStore.shared.activeCookie.isEmpty else { return }
        cloud115PrefetchTask = Task { [weak self] in
            guard let self else { return }
            MOMRuntimeLog.log("[Jav] 115 云播后台预取开始 code=\(self.item.code)")
            await self.loadPlaybackSource(.cloud115, force: false)
            let ready = (self.streamsBySource[.cloud115]?.isEmpty == false)
            self.cloud115PrefetchTask = nil
            MOMRuntimeLog.log("[Jav] 115 云播后台预取结束 code=\(self.item.code) ok=\(ready)")
        }
    }

    /// PikPak 独立按钮：只在用户点击「PikPak 播放」后解析磁力/ed2k 离线秒播，
    /// 不进入内置四源自动探测、自动选源或线路面板。
    func startPikPakPlayback() async {
        guard !isPikPakRunning else { return }
        pikPakError = nil
        isPikPakRunning = true
        pikPakStage = "正在准备 PikPak 秒播…"
        defer { isPikPakRunning = false }
        if !PikPakAccountStore.shared.isLoggedIn {
            let message = "未登录，不可用"
            sourceErrors[.pikPak] = message
            pikPakStage = message
            pikPakError = message
            MOMRuntimeLog.log("[Jav] PikPak 按钮不可用 code=\(item.code) reason=未登录")
            return
        }
        if item.magnets.isEmpty {
            let message = "当前详情未解析到磁力资源，无法使用 PikPak 秒播"
            sourceErrors[.pikPak] = message
            pikPakStage = message
            pikPakError = message
            MOMRuntimeLog.log("[Jav] PikPak 按钮不可用 code=\(item.code) reason=无磁力资源")
            return
        }
        if (streamsBySource[.pikPak] ?? []).isEmpty {
            let retry = sourceErrors[.pikPak] != nil
            await loadPlaybackSource(.pikPak, force: retry)
        }
        if let streams = streamsBySource[.pikPak], !streams.isEmpty {
            pikPakStage = "PikPak 解析完成，正在起播…"
            pikPakError = nil
            prewarmGateway(streams, source: .pikPak)
            var pikItem = item
            pikItem.streams = streams
            pikItem.previewOnly = false
            playback = JavPlaybackRequest(item: pikItem, streams: streams)
            MOMRuntimeLog.log("[Jav] PikPak 按钮起播 code=\(item.code) streams=\(streams.count) 独立入口=true 不影响正片选源")
        } else if let error = sourceErrors[.pikPak], !error.isEmpty {
            pikPakStage = error
            pikPakError = error
            MOMRuntimeLog.log("[Jav] PikPak 按钮失败 code=\(item.code) error=\(error)")
        } else {
            let message = "PikPak 未返回可用的播放地址"
            pikPakStage = message
            pikPakError = message
        }
    }

    /// 播放源可用性（供线路半屏面板实时展示）；不可用必须携带具体原因。
    enum SourceAvailability: Equatable {
        case probing(String)
        case ready(String)
        case available(Int)
        case unavailable(String)
    }

    func availability(of source: JavPlaybackSource) -> SourceAvailability {
        if loadingSources.contains(source) {
            return .probing(sourceProgress[source] ?? "检测中…")
        }
        if let streams = streamsBySource[source] {
            return streams.isEmpty ? .unavailable("未返回可播放的正片线路") : .available(streams.count)
        }
        if let error = sourceErrors[source], !error.isEmpty {
            return .unavailable(error)
        }
        if source == .pikPak && !PikPakAccountStore.shared.isLoggedIn {
            return .unavailable("未登录，不可用")
        }
        if source == .pikPak && !item.detailLoaded {
            return .unavailable("等待详情页解析磁力链接")
        }
        if source == .pikPak && item.magnets.isEmpty {
            return .unavailable("当前详情未解析到磁力资源，无法使用 PikPak 秒播")
        }
        if source == .cloud115 {
            if !item.detailLoaded { return .unavailable("等待详情页解析资源链接") }
            if item.magnets.isEmpty { return .unavailable("当前详情未解析到磁力或 ed2k 资源，无法使用 115 云播") }
            if Peach115AccountStore.shared.activeCookie.isEmpty {
                return .unavailable("尚未登录 115 网盘，请先到「设置 → 网盘登录凭证」完成登录")
            }
            return .ready("点击提交磁力 / ed2k 到 115 云下载并起播")
        }
        if item.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .unavailable("JavRanking 未解析到番号，无法检索该线路")
        }
        return .probing("检测中…")
    }

    /// 用户手动选源：立即生效并标记为已选择，后台另一源完成后不再覆盖。
    /// 115 云播是详情页独立按钮，禁止通过线路面板进入正片选源。
    func selectPlaybackSource(_ source: JavPlaybackSource) {
        guard source != .cloud115, source != .pikPak else {
            MOMRuntimeLog.log("[Jav] 忽略独立入口选源请求：115 云播与 PikPak 仅允许详情页独立按钮进入")
            return
        }
        didAutoSelectSource = true
        isAutoDetecting = false
        guard source != playbackSource else { return }
        playbackSource = source
        playbackError = nil
        gateHost = nil
        if let error = sourceErrors[source], !error.isEmpty {
            playbackError = error
        }
        if let streams = streamsBySource[source], !streams.isEmpty {
            prewarmGateway(streams, source: source)
        } else if source == .pikPak && !PikPakAccountStore.shared.isLoggedIn {
            sourceErrors[.pikPak] = "未登录，不可用"
            playbackError = sourceErrors[.pikPak]
        } else if source == .pikPak && item.magnets.isEmpty {
            sourceErrors[.pikPak] = "当前详情未解析到磁力资源，无法使用 PikPak 秒播"
            playbackError = sourceErrors[.pikPak]
        } else {
            launchResolution(for: source)
        }
        syncActiveStreams()
        MOMRuntimeLog.log("[Jav] 手动切换播放源 source=\(source.displayName) streams=\(streamsBySource[source]?.count ?? 0)")
    }

    /// 自动选源规则：内置四源都可用优先 JavPlayPro；JavPlayPro 不可用时依次尝试 123AV、JavDay、Jable；
    /// PikPak 与 115 云播不参与内置四源自动探测和选源。
    private func finalizeAutoSelectionIfNeeded() {
        guard !didAutoSelectSource else { return }
        let proStreams = streamsBySource[.javPlayPro] ?? []
        let avStreams = streamsBySource[.av123] ?? []
        let dayStreams = streamsBySource[.javDay] ?? []
        let jableStreams = streamsBySource[.jable] ?? []
        if !proStreams.isEmpty {
            chooseAutoSource(.javPlayPro)
            return
        }
        let proFinished = streamsBySource[.javPlayPro] != nil || sourceErrors[.javPlayPro] != nil
        if proFinished, !avStreams.isEmpty {
            chooseAutoSource(.av123)
            return
        }
        if proFinished, !dayStreams.isEmpty, avStreams.isEmpty {
            // 123AV 仍在探测中，继续等待，避免过早落到 JavDay。
            if loadingSources.contains(.av123) { return }
            chooseAutoSource(.javDay)
            return
        }
        // 独立入口（115 云播/PikPak）不参与四源自动选源，不能拖住 JavPlayPro/123AV/JavDay/Jable 的落选。
        guard loadingSources.subtracting([.cloud115, .pikPak]).isEmpty else { return }
        if !avStreams.isEmpty {
            chooseAutoSource(.av123)
        } else if !dayStreams.isEmpty {
            chooseAutoSource(.javDay)
        } else if !jableStreams.isEmpty {
            chooseAutoSource(.jable)
        } else if streamsBySource[.javPlayPro] != nil || streamsBySource[.av123] != nil
                    || streamsBySource[.javDay] != nil || streamsBySource[.jable] != nil
                    || sourceErrors[.javPlayPro] != nil || sourceErrors[.av123] != nil
                    || sourceErrors[.javDay] != nil || sourceErrors[.jable] != nil {
            chooseAutoSource(.javPlayPro)
        }
    }

    private func chooseAutoSource(_ chosen: JavPlaybackSource) {
        didAutoSelectSource = true
        isAutoDetecting = false
        let changed = chosen != playbackSource
        playbackSource = chosen
        gateHost = nil
        playbackError = sourceErrors[chosen]
        syncActiveStreams()
        if changed, let streams = streamsBySource[chosen], !streams.isEmpty {
            prewarmGateway(streams, source: chosen)
        }
        let proText = streamsBySource[.javPlayPro].map { "\($0.count)" } ?? "0"
        let avText = streamsBySource[.av123].map { "\($0.count)" } ?? "0"
        let dayText = streamsBySource[.javDay].map { "\($0.count)" } ?? "0"
        let jableText = streamsBySource[.jable].map { "\($0.count)" } ?? "0"
        MOMRuntimeLog.log("[Jav] 自动探测选源 code=\(item.code) JavPlayPro=\(proText) 123AV=\(avText) JavDay=\(dayText) Jable=\(jableText) 采用=\(chosen.displayName)")
    }

    private func validateStreamReachability(_ stream: JavStream, source: JavPlaybackSource) async throws {
        guard let url = stream.url else {
            throw JavError.noPlayback("\(source.displayName) 播放地址无效")
        }
        var lastError: Error?
        for attempt in 0..<2 {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 12
            for (key, value) in stream.headers {
                request.setValue(value, forHTTPHeaderField: key)
            }
            request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw JavError.noPlayback("\(source.displayName) 返回非 HTTP 响应")
                }
                guard (200...299).contains(http.statusCode), !data.isEmpty else {
                    let error = JavError.noPlayback("\(source.displayName) 资源地址不可达（HTTP \(http.statusCode)）")
                    if http.statusCode >= 500, attempt == 0 {
                        lastError = error
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        continue
                    }
                    throw error
                }
                return
            } catch let error as JavError {
                throw error
            } catch {
                lastError = error
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    continue
                }
            }
        }
        throw lastError ?? JavError.noPlayback("\(source.displayName) 资源地址不可达")
    }

    func loadPlaybackSource(_ source: JavPlaybackSource, force: Bool) async {
        if item.prefersLocalJavPlayback {
            await loadJavcosmosPlayback(force: force)
            return
        }
        if force {
            streamsBySource.removeValue(forKey: source)
            sourceErrors.removeValue(forKey: source)
        } else if streamsBySource[source] != nil || loadingSources.contains(source) {
            return
        }
        loadingSources.insert(source)
        if playbackSource == source { playbackError = nil }
        MOMRuntimeLog.log("[Jav] 开始解析播放源 code=\(item.code) source=\(source.displayName)")
        do {
            let streams = try await JavService.shared.playback(
                for: item,
                source: source,
                progress: { [weak self] text, percent in
                    let progressText: String
                    if percent > 0, !text.contains("%") {
                        progressText = "\(text) \(Int(percent))%"
                    } else {
                        progressText = text
                    }
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.sourceProgress[source] = progressText
                        if source == .cloud115 {
                            self.cloud115Stage = text
                            self.cloud115Percent = max(0, min(100, percent))
                            if self.cloud115StartedAt == nil { self.cloud115StartedAt = Date() }
                        }
                    }
                },
                forceRefresh: force
            )
            guard !streams.isEmpty else {
                throw JavError.noPlayback("\(source.displayName) 没有可播放的正片资源")
            }
            // 自动探测不能只看解析接口是否成功：JavPlayPro 偶发返回已失效的容器地址（CDN 404），
            // 这里对首条线路做一次轻量首字节探测，确认远端真的可达后才标记「可用」。
            // 115 云播直链由分块引擎统一回源并立刻预热首尾块；不再额外发一次 URLSession 探测请求，
            // 既省 0.4s，也避免在预热占用 2 条并发槽位时再插一条探测连接触发 403 pmt。
            if (!MOMCloudConfig.isEnabled || item.prefersLocalJavPlayback), source != .cloud115, let first = streams.first {
                try await validateStreamReachability(first, source: source)
            }
            streamsBySource[source] = streams
            sourceErrors.removeValue(forKey: source)
            if playbackSource == source {
                playbackError = nil
            }
            if playbackSource == source || source == .cloud115 {
                prewarmGateway(streams, source: source)
            }
            if source != .cloud115 {
                syncActiveStreams()
            }
            startQualityProbeIfNeeded(for: source)
            MOMRuntimeLog.log("[Jav] 播放源就绪 code=\(item.code) source=\(source.displayName) streams=\(streams.count)")
        } catch is CancellationError {
            loadingSources.remove(source)
            finalizeAutoSelectionIfNeeded()
            return
        } catch {
            let message = error.localizedDescription
            sourceErrors[source] = message
            if source != .cloud115,
               let gate = error as? MOMGateError,
               case .challenge(let host) = gate {
                gateHost = host
            }
            if source == .cloud115 {
                cloud115Stage = message
            } else if playbackSource == source {
                playbackError = message
            }
            MOMRuntimeLog.log("[Jav] 播放源失败 code=\(item.code) source=\(source.displayName) error=\(message)")
        }
        loadingSources.remove(source)
        sourceProgress.removeValue(forKey: source)
        finalizeAutoSelectionIfNeeded()
    }

    /// 后台探测真实清晰度：不阻塞播放源就绪、不拖慢起播与 115 预取，探测完成后回填线路标签。
    private func startQualityProbeIfNeeded(for source: JavPlaybackSource) {
        guard !probingQualitySources.contains(source) else { return }
        guard let current = streamsBySource[source],
              current.contains(where: { $0.displayQuality == "未知" }) else { return }
        let unknownCount = current.filter { $0.displayQuality == "未知" }.count
        probingQualitySources.insert(source)
        MOMRuntimeLog.log("[Jav] 后台清晰度探测开始 code=\(item.code) source=\(source.displayName) unknown=\(unknownCount)")
        Task { [weak self] in
            let measured: [String: String] = await withTaskGroup(of: (String, String?).self) { group in
                for stream in current where stream.displayQuality == "未知" {
                    guard let url = stream.url else { continue }
                    let streamID = stream.id
                    let kind = stream.kind
                    let container = stream.container
                    let headers = stream.headers
                    group.addTask {
                        let quality = await JavQualityProbe.probeStream(
                            url: url,
                            kind: kind,
                            container: container,
                            headers: headers,
                            timeout: 6
                        )
                        return (streamID, quality)
                    }
                }
                var result: [String: String] = [:]
                for await (streamID, quality) in group {
                    if let quality, !quality.isEmpty, quality != "自动" {
                        result[streamID] = quality
                    }
                }
                return result
            }
            guard let self else { return }
            self.probingQualitySources.remove(source)
            guard let latest = self.streamsBySource[source], !latest.isEmpty else { return }
            guard !measured.isEmpty else {
                MOMRuntimeLog.log("[Jav] 后台清晰度探测未命中 code=\(self.item.code) source=\(source.displayName)")
                return
            }
            let updated = latest.map { stream -> JavStream in
                guard let quality = measured[stream.id] else { return stream }
                return stream.withQuality(quality)
            }
            self.streamsBySource[source] = updated
            if self.playbackSource == source {
                self.item.streams = updated
                self.syncActiveStreams()
            }
            let labels = updated.map(\.displayQuality).joined(separator: "/")
            MOMRuntimeLog.log("[Jav] 后台清晰度探测完成 code=\(self.item.code) source=\(source.displayName) qualities=\(labels)")
        }
    }

    /// JAV 详情页独立的 115 云播按钮：点击后提交/接管磁力、轮询云端文件并直接起播。
    /// 115 云播与正片主按钮完全隔离：不修改 playbackSource、不干预内置线路自动选源、
    /// 不写入正片 playbackError，也不覆盖详情页用于正片的 item.streams。
    func startCloud115Playback() async {
        guard !isCloud115Running else { return }
        cloud115Error = nil
        isCloud115Running = true
        cloud115StartedAt = Date()
        cloud115Stage = "正在准备 115 云播…"
        cloud115Percent = 0
        sourceProgress[.cloud115] = cloud115Stage
        defer {
            isCloud115Running = false
        }
        // 若后台预取仍在进行，直接等待同一份在途结果；只有已有失败记录且尚无线路时才重试，
        // 避免旧版 force=true 丢弃在途/已就绪解析、浪费 2~6 秒重复提交与定位。
        if (streamsBySource[.cloud115] ?? []).isEmpty, loadingSources.contains(.cloud115) {
            cloud115Stage = sourceProgress[.cloud115] ?? "115 云播预热中，马上起播…"
            var waited: Double = 0
            while loadingSources.contains(.cloud115), waited < 1800 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                waited += 0.05
                if let stage = sourceProgress[.cloud115], !stage.isEmpty { cloud115Stage = stage }
            }
        }
        if (streamsBySource[.cloud115] ?? []).isEmpty {
            let retry = sourceErrors[.cloud115] != nil
            await loadPlaybackSource(.cloud115, force: retry)
        }
        if let streams = streamsBySource[.cloud115], !streams.isEmpty {
            prewarmGateway(streams, source: .cloud115)
            cloud115Stage = "115 云播解析完成，正在起播…"
            cloud115Percent = 100
            cloud115Error = nil
            // 115 按钮只播放 115 自己的线路：用独立副本承载播放请求，禁止混入或自动切换到内置线路。
            var cloudItem = item
            cloudItem.streams = streams
            cloudItem.previewOnly = false
            playback = JavPlaybackRequest(item: cloudItem, streams: streams)
            MOMRuntimeLog.log("[Jav] 115 云播按钮起播 code=\(item.code) streams=\(streams.count) 同源限定=true 不影响正片选源")
        } else if let error = sourceErrors[.cloud115], !error.isEmpty {
            cloud115Stage = error
            cloud115Error = error
            MOMRuntimeLog.log("[Jav] 115 云播按钮失败 code=\(item.code) error=\(error)")
        } else {
            let message = "115 云播未返回可用的播放地址"
            cloud115Stage = message
            cloud115Error = message
        }
    }

    func preparePlayback(selectedStream: JavStream? = nil) async {
        if let selectedStream {
            let source = selectedStream.playbackSource ?? playbackSource
            // 指定线路只播这一条，不自动切换到同源或其它源线路。
            playback = JavPlaybackRequest(item: item, streams: [selectedStream])
            MOMRuntimeLog.log("[Jav] 播放指定线路 code=\(item.code) source=\(source.displayName) title=\(selectedStream.title) 同源限定=true")
            return
        }
        let source = primaryPlaybackSource
        if playbackSource == .cloud115 {
            playbackSource = source
        }
        if let streams = streamsBySource[source], !streams.isEmpty {
            playback = JavPlaybackRequest(item: item, streams: streams)
            return
        }
        guard !isResolving else { return }
        isResolving = true
        playbackError = nil
        gateHost = nil
        await loadPlaybackSource(source, force: true)
        if let streams = streamsBySource[source], !streams.isEmpty {
            item.streams = streams
            item.previewOnly = false
            prewarmGateway(streams, source: source)
            playback = JavPlaybackRequest(item: item, streams: streams)
            MOMRuntimeLog.log("[Jav] 正片可播放 code=\(item.code) source=\(source.displayName) streams=\(streams.count) 同源限定=true")
        } else if let error = sourceErrors[source] {
            playbackError = error
            MOMRuntimeLog.log("[Jav] 正片准备失败 code=\(item.code) source=\(source.displayName) error=\(error)")
        }
        isResolving = false
    }

    func reloadAfterPass() async {
        await load(force: true)
    }

    private func syncActiveStreams() {
        let source = primaryPlaybackSource
        let streams = streamsBySource[source] ?? []
        item.streams = streams
        item.previewOnly = streams.isEmpty
    }

    /// 详情页拿到播放源线路后立即在后台预热回环网关（主列表 → variant → 首 3 个正片分片），
    /// 用户浏览详情时完成回源，点击播放直接命中缓存实现秒开。
    /// 播放计划严格按播放源隔离：115 云播只带 115 线路，内置源只带各自线路，禁止跨源自动兜底。

    private func prewarmGateway(_ streams: [JavStream], source: JavPlaybackSource) {
        let prepared: [(URL, [String: String])] = streams.prefix(4).compactMap { stream in
            guard let remote = stream.url else { return nil }
            return (remote, JavService.shared.gatewayHeaders(for: source, stream: stream))
        }
        guard !prepared.isEmpty else { return }
        Task.detached(priority: .utility) {
            for (remote, headers) in prepared {
                if source == .cloud115 {
                    PeachPlaybackGateway.shared.prewarm(for: remote, headers: headers)
                } else {
                    JavPlaybackGateway.shared.prewarm(remote: remote, headers: headers)
                }
            }
        }
    }

    private func capture(_ error: Error) {
        if let gate = error as? MOMGateError, case .challenge(let host) = gate {
            gateHost = host
            errorMessage = nil
        } else {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 详情页

public struct JavDetailView: View {
    @StateObject private var model: JavDetailModel
    @StateObject private var favorites = JavFavoritesStore.shared
    @Namespace private var zoomNamespace
    @State private var expandedSynopsis = false
    @State private var expandedReviews = false
    @State private var showSourceSheet = false
    @State private var showMagnetSheet = false
    @State private var stillViewer: BuyGuaImageViewerPayload?
    @State private var reviewCopyHint: String?
    @State private var reviewCopyHintTask: Task<Void, Never>?

    public init(item: JavItem) {
        _model = StateObject(wrappedValue: JavDetailModel(item: item))
    }

    /// 亮色强调底（Brand.accent）上的高对比深色前景，用于小徽标与主播放按钮。
    private var selectedLabelColor: Color {
        Brand.onAccent
    }

    /// 主播放按钮使用深一档强调玻璃底 + 纯白前景，深浅模式均清晰可读。
    private var primaryLabelColor: Color {
        Brand.onAccentControl
    }

    public var body: some View {
        ZStack {
            JavBlurredCoverBackground(
                urlString: model.item.coverURLString,
                source: model.item.source
            )
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.md) {
                        hero
                        if hasHeroMeta {
                            heroTagRow
                                .padding(.horizontal, Space.margin)
                        }
                        titleBlock
                            .padding(.horizontal, Space.margin)
                        actionRow
                            .padding(.horizontal, Space.margin)
                        // LTX精选详情走 javcosmos 源站线路，不展示 115 / PikPak 等 JAV 内置线路按钮。
                        if !model.item.prefersLocalJavPlayback {
                            cloud115PlayButton
                                .padding(.horizontal, Space.margin)
                            pikPakPlayButton
                                .padding(.horizontal, Space.margin)
                        }

                        if let host = model.gateHost {
                            gateBanner(host: host)
                                .padding(.horizontal, Space.margin)
                        }
                        if let playbackError = model.playbackError, !model.isAutoDetecting {
                            playbackErrorCard(playbackError)
                                .padding(.horizontal, Space.margin)
                        }
                        if let errorMessage = model.errorMessage {
                            loadErrorCard(errorMessage)
                                .padding(.horizontal, Space.margin)
                        }
                        if model.item.prefersLocalJavPlayback {
                            javcosmosLinksCard
                                .padding(.horizontal, Space.margin)
                        }
                        metadataCard
                            .padding(.horizontal, Space.margin)
                        if !(model.item.stills ?? []).isEmpty {
                            stillsCard
                                .padding(.horizontal, Space.margin)
                        }
                        if !(model.item.reviews ?? []).isEmpty {
                            reviewsCard
                                .padding(.horizontal, Space.margin)
                        }
                        sourceNote
                            .padding(.horizontal, Space.margin)
                    }
                    .padding(.bottom, Space.xxl)
                }
            }
        }
        .navigationTitle(model.item.code.isEmpty ? "JAV" : model.item.code)
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .task { await model.load() }
        .momZoomNavigation(item: $model.playback) { request in
            JavPlayerHost(request: request, zoomNamespace: zoomNamespace) {
                model.playback = nil
            }
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            .momZoomFullScreenChrome()
        }
        .sheet(isPresented: $showSourceSheet) {
            JavSourceSheet(model: model)
                .modifier(JavMediumSheetDetent())
        }
        .sheet(isPresented: $showMagnetSheet) {
            JavMagnetSheet(
                magnets: model.item.magnets,
                fallbackTitle: model.item.displayTitle,
                magnetTags: model.item.magnetTags ?? [:],
                sheetTitle: model.item.prefersLocalJavPlayback ? "磁力 / ed2k 资源" : "磁力资源",
                emptyMessage: model.item.prefersLocalJavPlayback ? "javcosmos 暂未返回磁力 / ed2k 链接" : "暂无磁力链接"
            )
            .modifier(JavMediumSheetDetent())
        }

        .fullScreenCover(item: $stillViewer) { payload in
            BuyGuaImageViewer(
                payload: payload,
                imageLoader: { url in
                    let headers = await MainActor.run { JavService.shared.coverHeaders(for: .javranking) }
                    return await JavImageLoader.shared.loadImage(urlString: url, headers: headers)
                }
            )
        }
        .overlay(alignment: .bottom) {
            if let hint = reviewCopyHint {
                Text(hint)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(0.78))
                    )
                    .padding(.bottom, 30)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    .allowsHitTesting(false)
                    .accessibilityLabel(hint)
            }
        }
    }

    /// 把评论正文切成「普通文字 + 可点击资源链接」富文本；链接使用内部 scheme 承载原始链接，
    /// 避免 magnet / ed2k 中的特殊字符导致 URL(string:) 失败，点击后由 openURL 拦截直接复制。
    private func renderedReviewText(_ content: String) -> (attributed: AttributedString, copyTargets: [String: String]) {
        var attributed = AttributedString()
        var targets: [String: String] = [:]
        var linkIndex = 0
        for segment in JavReviewTextParser.segments(from: content) {
            switch segment {
            case .text(let text):
                var part = AttributedString(text)
                part.foregroundColor = Color.primary.opacity(0.86)
                attributed.append(part)
            case .resourceLink(let link):
                var part = AttributedString(link)
                part.foregroundColor = Color.blue
                part.underlineStyle = .single
                if let tokenURL = URL(string: "momreviewcopy://link/\(linkIndex)") {
                    part.link = tokenURL
                    targets[tokenURL.absoluteString] = link
                }
                attributed.append(part)
                linkIndex += 1
            }
        }
        return (attributed, targets)
    }

    private func copyReviewText(_ text: String, hint: String) {
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        UISelectionFeedbackGenerator().selectionChanged()
        reviewCopyHintTask?.cancel()
        withAnimation(Motion.toast) { reviewCopyHint = hint }
        reviewCopyHintTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(Motion.toast) { reviewCopyHint = nil }
        }
    }

    private var hero: some View {
        JavCoverImage(
            urlString: model.item.coverURLString,
            source: model.item.source,
            contentMode: .fit,
            adaptsToOriginalAspect: true,
            fallbackAspectRatio: CGFloat(JavCoverAspect.ratio)
        )
        .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .padding(.horizontal, Space.margin)
        .padding(.top, Space.xs)
    }

    private var hasHeroMeta: Bool {
        !model.item.code.isEmpty || !model.item.releaseDate.isEmpty || !model.item.score.isEmpty
    }

    /// 详情封面下方的番号、发行日期与评分标签（不再覆盖在封面上）。
    private var heroTagRow: some View {
        HStack(spacing: Space.xs) {
            if !model.item.code.isEmpty {
                Text(model.item.code)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }
            if !model.item.releaseDate.isEmpty {
                Text(String(model.item.releaseDate.prefix(10)))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(TextColor.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.07), in: Capsule())
            }
            Spacer(minLength: 0)
            if !model.item.score.isEmpty {
                Label(model.item.score, systemImage: "star.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Brand.accentText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Brand.accent.opacity(0.12), in: Capsule())
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(model.item.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: Space.xs) {
                Text(model.item.prefersLocalJavPlayback ? "javcosmos LTX" : "JavRanking")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.accentText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Brand.accent.opacity(0.14), in: Capsule())
                Text(model.item.prefersLocalJavPlayback ? "源站详情 · 磁力 / ed2k · 源站 HLS 秒播" : "正片 · 内置线路自动优选")
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                Spacer(minLength: 0)
            }
        }
    }

    private var isPreparing: Bool {
        model.isAutoDetecting
            || model.isResolving
            || model.isLoadingActiveSource
            || (model.item.prefersLocalJavPlayback && model.isLoading)
            || (model.isLoading && model.item.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.item.detailLoaded)
    }

    private var isPlayDisabled: Bool {
        isPreparing
    }

    private var actionSubtitle: String {
        if model.item.prefersLocalJavPlayback {
            if model.isLoading || model.isLoadingActiveSource {
                return "正在准备 javcosmos 源站线路…"
            }
            if let error = model.activeSourceError, model.activeStreams.isEmpty, !error.isEmpty {
                return "javcosmos 源站线路暂不可用，点击重试"
            }
            if model.activeStreams.isEmpty {
                return "javcosmos 源站 HLS · 点击解析线路"
            }
            let quality = model.activeStreams.first?.quality ?? "未知"
            return "javcosmos 源站 HLS · \(quality)"
        }
        if model.isAutoDetecting {
            return "正在探测 JavPlayPro / 123AV / JavDay / Jable 可用性…"
        }
        if model.isResolving || model.isLoadingActiveSource {
            return "正在解析 \(model.playbackLabel(model.playbackSource)) 正片…"
        }
        if model.isLoading && model.item.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.item.detailLoaded {
            return "正在读取 JavRanking 详情…"
        }
        if let error = model.activeSourceError, model.activeStreams.isEmpty, !error.isEmpty {
            return "\(model.playbackLabel(model.playbackSource)) 暂不可用，点击重试"
        }
        if model.activeStreams.isEmpty {
            return "\(model.playbackLabel(model.playbackSource)) · 点击解析正片"
        }
        return "\(model.playbackLabel(model.playbackSource)) · \(model.activeStreams.count) 条线路"
    }

    private var selectedLabelUIColor: UIColor {
        UIColor(Brand.onAccent)
    }

    /// 独立的 115 云播入口：不占用线路面板，点击直接解析并起播，解析期间显示阶段与毫秒计时。
    /// 计时刷新只包裹运行中的一行文本（20Hz），不再用 1ms TimelineView 包住整个按钮重算布局。
    private var cloud115PlayButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task { await model.startCloud115Playback() }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: Space.xs) {
                    Group {
                        if model.isCloud115Running {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(Brand.accentText)
                        } else {
                            Image(systemName: "icloud.and.arrow.down.fill")
                                .momScaledFont(15, weight: .semibold)
                        }
                    }
                    .frame(width: 22, height: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text("115 云播")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if !model.isCloud115Running {
                                Image(systemName: "play.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                        }
                        Text(model.isCloud115Running
                             ? (model.cloud115Stage.isEmpty ? "正在解析 115 云播…" : model.cloud115Stage)
                             : cloud115ButtonSubtitle)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(model.cloud115Error == nil ? TextColor.secondary : StateColor.error)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if model.isCloud115Running {
                    cloud115ElapsedText
                    ProgressView(value: min(max(model.cloud115Percent, 0), 100), total: 100)
                        .progressViewStyle(.linear)
                        .tint(Brand.accent)
                }
            }
            .padding(.horizontal, Space.sm)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(JavGlassButtonSurface())
        }
        .buttonStyle(JavPressStyle(scale: 0.985))
        .disabled(model.isCloud115Running)
        .accessibilityLabel("115 云播")
        .accessibilityValue(cloud115AccessibilityValue)
    }

    private var cloud115ElapsedText: some View {
        TimelineView(.periodic(from: model.cloud115StartedAt ?? .now, by: 0.05)) { context in
            let elapsedMs = model.cloud115StartedAt.map { max(0, Int(context.date.timeIntervalSince($0) * 1000)) } ?? 0
            Text("\(String(format: "%.0f", model.cloud115Percent))% · \(elapsedMs) ms")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var cloud115AccessibilityValue: String {
        if model.isCloud115Running {
            return "\(model.cloud115Stage) \(Int(model.cloud115Percent))%"
        }
        if let error = model.cloud115Error, !error.isEmpty { return error }
        switch model.availability(of: .cloud115) {
        case .probing(let text): return text
        case .ready(let text): return text
        case .available(let count): return "已就绪，\(count) 条线路"
        case .unavailable(let text): return text
        }
    }

    private var cloud115ButtonSubtitle: String {
        if model.isCloud115Running {
            return model.cloud115Stage.isEmpty ? "正在解析 115 云播…" : model.cloud115Stage
        }
        if let error = model.cloud115Error, !error.isEmpty { return error }
        return "独立播放按钮 · 自动提交磁力 / ed2k 并起播"
    }

    /// 独立的 PikPak 播放按钮：位于 115 云播下方，点击后才用磁力/ed2k 离线秒播，不进入内置四源。
    private var pikPakPlayButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task { await model.startPikPakPlayback() }
        } label: {
            HStack(spacing: Space.xs) {
                Group {
                    if model.isPikPakRunning {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(Brand.accentText)
                    } else {
                        Image(systemName: "bolt.circle.fill")
                            .momScaledFont(15, weight: .semibold)
                    }
                }
                .frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text("PikPak 播放")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if !model.isPikPakRunning {
                            Image(systemName: "play.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                    }
                    Text(pikPakButtonSubtitle)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(model.pikPakError == nil ? TextColor.secondary : StateColor.error)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, Space.sm)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(JavGlassButtonSurface())
        }
        .buttonStyle(JavPressStyle(scale: 0.985))
        .disabled(model.isPikPakRunning)
        .accessibilityLabel("PikPak 播放")
        .accessibilityValue(pikPakButtonSubtitle)
    }

    private var pikPakButtonSubtitle: String {
        if model.isPikPakRunning {
            return model.pikPakStage.isEmpty ? "正在准备 PikPak 秒播…" : model.pikPakStage
        }
        if let error = model.pikPakError, !error.isEmpty { return error }
        switch model.availability(of: .pikPak) {
        case .probing(let text): return text
        case .ready(let text): return text
        case .available(let count): return "已就绪，\(count) 条线路"
        case .unavailable(let text): return text
        }
    }

    private var actionRow: some View {
        HStack(spacing: Space.xs) {
            Button {
                Task { await model.preparePlayback() }
            } label: {
                HStack(spacing: Space.xs) {
                    Group {
                        if isPreparing {
                            ProgressView()
                                .controlSize(.small)
                                .tint(primaryLabelColor)
                        } else {
                            Image(systemName: "play.fill")
                                .momScaledFont(15, weight: .bold)
                        }
                    }
                    .frame(width: 22, height: 22)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("播放正片")
                            .font(.headline)
                            .foregroundStyle(primaryLabelColor)
                            .multilineTextAlignment(.leading)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text(actionSubtitle)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(primaryLabelColor)
                            .multilineTextAlignment(.leading)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }
                .foregroundStyle(primaryLabelColor)
                .padding(.horizontal, Space.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 56)
                .modifier(JavGlassPrimaryButton())
                .opacity(isPlayDisabled ? 0.68 : 1)
            }
            .buttonStyle(JavPressStyle(scale: 0.98))
            .momZoomCapsuleSource(id: "jav-player", in: zoomNamespace, height: 56)
            .disabled(isPlayDisabled)
            .accessibilityLabel("播放正片")
            .accessibilityValue(model.item.prefersLocalJavPlayback ? "播放源 javcosmos 源站 HLS" : "播放源 \(model.playbackLabel(model.playbackSource))")
            .accessibilityHint("使用当前播放源打开播放器并自动播放正片")

            favoriteButton
            // LTX精选详情使用 javcosmos 源站线路，取消线路按钮，避免展示 JAV 内置四源。
            if !model.item.prefersLocalJavPlayback {
                sourceButton
            }
            magnetButton
        }
    }

    /// 播放按钮右侧「喜欢」按钮：独立写入 JAV 模块喜欢存储，与 Hub 隔离。
    private var favoriteButton: some View {
        let liked = favorites.isFavorite(model.item)
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(Motion.favorite) {
                _ = favorites.toggle(model.item)
            }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .momScaledFont(16, weight: .semibold)
                    .foregroundStyle(liked ? StateColor.error : Color.primary)
                Text(liked ? "已喜欢" : "喜欢")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(TextColor.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(width: 50, height: 50)
            .modifier(JavGlassCircle())
            .contentShape(Circle())
        }
        .buttonStyle(JavPressStyle())
        .accessibilityLabel(liked ? "取消喜欢" : "喜欢")
        .accessibilityValue(liked ? "已喜欢" : "未喜欢")
    }

    /// 播放按钮右侧「线路」按钮：打开半屏面板显示五个内置播放源与实时状态（115 云播不参与）。
    private var sourceButton: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            showSourceSheet = true
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "list.bullet")
                    .momScaledFont(16, weight: .semibold)
                    .foregroundStyle(.primary)
                Text("线路")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(TextColor.secondary)
            }
            .frame(width: 50, height: 50)
            .modifier(JavGlassCircle())
            .contentShape(Circle())
        }
        .buttonStyle(JavPressStyle())
        .accessibilityLabel("播放线路")
        .accessibilityValue(sourceAccessibilitySummary)
    }

    private var sourceAccessibilitySummary: String {
        JavPlaybackSource.primaryOrder.map { source in
            switch model.availability(of: source) {
            case .probing(let text): return "\(source.displayName) \(text)"
            case .ready(let text): return "\(source.displayName) 可启动，\(text)"
            case .available(let count): return "\(source.displayName) 可用 \(count) 条"
            case .unavailable: return "\(source.displayName) 不可用"
            }
        }.joined(separator: "，")
    }

    /// 播放按钮右侧「磁力」按钮：原信息卡底部的磁力链接迁移至此，点开半屏 sheet。
    private var magnetButton: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            showMagnetSheet = true
        } label: {
            VStack(spacing: 2) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "link")
                        .momScaledFont(16, weight: .semibold)
                        .foregroundStyle(.primary)
                    if !model.item.magnets.isEmpty {
                        Text("\(model.item.magnets.count)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Brand.onAccentControl)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 15, minHeight: 15)
                            .background(Brand.accentControl, in: Capsule())
                            .offset(x: 10, y: -7)
                    }
                }
                .frame(height: 20)
                Text(model.item.prefersLocalJavPlayback ? "链接" : "磁力")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(TextColor.secondary)
            }
            .frame(width: 50, height: 50)
            .modifier(JavGlassCircle())
            .contentShape(Circle())
        }
        .buttonStyle(JavPressStyle())
        .accessibilityLabel(model.item.prefersLocalJavPlayback ? "磁力 / ed2k 链接" : "磁力链接")
        .accessibilityValue(model.item.magnets.isEmpty ? "暂无磁力链接" : "\(model.item.magnets.count) 条")
    }

    /// LTX精选详情专用：直接展示 javcosmos 源站返回的磁力与 ed2k 链接（含主推资源和锁定时间），
    /// 可逐条复制；完整列表打开「磁力 / ed2k 资源」面板查看。
    private var javcosmosLinksCard: some View {
        let links = model.javcosmosMagnets?.resources ?? []
        let magnets = model.javcosmosMagnets
        return GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(spacing: Space.xs) {
                    Text("磁力 / ed2k")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    if let magnets {
                        Text("磁力 \(magnets.magnetCount) · ed2k \(magnets.ed2kCount)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(TextColor.secondary)
                    }
                }
                if let lockNotice = magnets?.ownerLockNotice, !lockNotice.isEmpty {
                    Text(lockNotice)
                        .font(.caption)
                        .foregroundStyle(StateColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let linkError = model.javcosmosLinkError, !linkError.isEmpty {
                    Text("资源链接获取失败：\(linkError)")
                        .font(.caption)
                        .foregroundStyle(StateColor.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if links.isEmpty {
                    Text(model.isLoading || magnets == nil ? "正在读取磁力 / ed2k…" : "javcosmos 暂未返回磁力 / ed2k 链接")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                } else {
                    VStack(spacing: Space.xs) {
                        ForEach(Array(links.prefix(4))) { link in
                            HStack(alignment: .center, spacing: Space.xs) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(link.title.isEmpty ? link.kindLabel : link.title)
                                        .font(.footnote.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                    Text(javcosmosLinkMeta(link))
                                        .font(.caption2)
                                        .foregroundStyle(TextColor.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Button("复制") {
                                    UIPasteboard.general.string = link.link
                                    UISelectionFeedbackGenerator().selectionChanged()
                                    copyReviewText(link.link, hint: link.isEd2k ? "已复制 ed2k 链接" : "已复制磁力链接")
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Brand.accentText)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Brand.accent.opacity(0.12), in: Capsule())
                                .buttonStyle(JavPressStyle())
                                .accessibilityLabel("复制\(link.kindLabel)链接")
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    if links.count > 4 {
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            showMagnetSheet = true
                        } label: {
                            Text("查看全部 \(links.count) 条磁力 / ed2k")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Brand.accentText)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 38)
                                .background(
                                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                                        .fill(Color.primary.opacity(0.05))
                                )
                        }
                        .buttonStyle(JavPressStyle())
                    }
                }
            }
        }
    }

    private func javcosmosLinkMeta(_ link: JavJavcosmosLink) -> String {
        var parts: [String] = [link.kindLabel]
        if !link.sizeText.isEmpty { parts.append(link.sizeText) }
        if !link.quality.isEmpty { parts.append(link.quality) }
        if !link.provider.isEmpty { parts.append(link.provider) }
        return parts.joined(separator: " · ")
    }

    private var stillsCard: some View {
        let stills = model.item.stills ?? []
        let preview = Array(stills.prefix(4))
        return GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(spacing: Space.xs) {
                    Text("剧照")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Text("\(stills.count) 张")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.sm) {
                        ForEach(Array(preview.enumerated()), id: \.offset) { index, url in
                            Button {
                                stillViewer = BuyGuaImageViewerPayload(
                                    urls: stills,
                                    startIndex: index,
                                    sourceID: "jav-stills-\(model.item.id)",
                                    title: model.item.code
                                )
                            } label: {
                                JavCoverImage(
                                    urlString: url,
                                    source: .javranking,
                                    contentMode: .fill,
                                    fallbackAspectRatio: 1.5
                                )
                                .frame(width: 208, height: 138)
                                .clipShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                                )
                            }
                            .buttonStyle(JavPressStyle(scale: 0.98))
                            .accessibilityLabel("查看第 \(index + 1) 张剧照")
                        }
                        if stills.count > preview.count {
                            Button {
                                stillViewer = BuyGuaImageViewerPayload(
                                    urls: stills,
                                    startIndex: 0,
                                    sourceID: "jav-stills-more-\(model.item.id)",
                                    title: model.item.code
                                )
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "photo.on.rectangle.angled")
                                        .font(.headline.weight(.semibold))
                                    Text("更多")
                                        .font(.caption.weight(.semibold))
                                    Text("全部 \(stills.count) 张")
                                        .font(.caption2)
                                        .foregroundStyle(TextColor.secondary)
                                }
                                .foregroundStyle(Brand.accentText)
                                .frame(width: 104, height: 138)
                                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                                )
                            }
                            .buttonStyle(JavPressStyle(scale: 0.98))
                            .accessibilityLabel("更多剧照，共 \(stills.count) 张")
                        }
                    }
                    .padding(.vertical, 1)
                }
                .accessibilityLabel("JavRanking 剧照，共 \(stills.count) 张")
            }
        }
    }

    private var reviewsCard: some View {
        let reviews = model.item.reviews ?? []
        let visible = expandedReviews ? reviews : Array(reviews.prefix(5))
        return GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(spacing: Space.xs) {
                    Text("评论")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Text("JavRanking · \(reviews.count) 条")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                }
                VStack(spacing: Space.xs) {
                    ForEach(visible) { review in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(review.author)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                if let rating = review.rating {
                                    Text(String(format: "%.1f", rating))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.orange)
                                }
                                Spacer(minLength: 0)
                                if !review.date.isEmpty {
                                    Text(review.date)
                                        .font(.caption2)
                                        .foregroundStyle(TextColor.secondary)
                                        .lineLimit(1)
                                }
                            }
                            let renderedReview = renderedReviewText(review.content)
                            Text(renderedReview.attributed)
                                .font(.footnote)
                                .lineLimit(4)
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .environment(\.openURL, OpenURLAction { url in
                                    guard let link = renderedReview.copyTargets[url.absoluteString] else {
                                        return .systemAction
                                    }
                                    let hint = JavReviewTextParser.isED2KLink(link) ? "已复制 ed2k 链接" : "已复制磁力链接"
                                    Task { @MainActor in
                                        copyReviewText(link, hint: hint)
                                    }
                                    return .handled
                                })
                                .onLongPressGesture(minimumDuration: 0.45, maximumDistance: 24) {
                                    copyReviewText(review.content, hint: "已复制评论")
                                }
                                .accessibilityAction(named: "复制评论") {
                                    copyReviewText(review.content, hint: "已复制评论")
                                }
                            HStack(spacing: 4) {
                                Image(systemName: "hand.thumbsup")
                                Text("\(review.likes)")
                            }
                            .font(.caption2)
                            .foregroundStyle(TextColor.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Space.sm)
                        .padding(.vertical, Space.xs)
                        .background(
                            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                    }
                }
                if reviews.count > 5 {
                    Button {
                        withAnimation(Motion.standard) { expandedReviews.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text(expandedReviews ? "收起评论" : "展开全部评论（共 \(reviews.count) 条）")
                            Image(systemName: expandedReviews ? "chevron.up" : "chevron.down")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.accentText)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(JavPressStyle())
                }
            }
        }
    }

    private var metadataCard: some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.md) {
                HStack(spacing: Space.xs) {
                    Text("信息")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    if model.isLoading && !model.item.detailLoaded {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Brand.accentText)
                    }
                }

                if !model.item.actors.isEmpty {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("女优")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(TextColor.secondary)
                        FlowTagRow(tags: model.item.actors)
                    }
                }

                if model.item.prefersLocalJavPlayback {
                    infoRow("番号", metadataValue(model.item.code, fallback: "未识别"))
                    infoRow("发行日期", metadataValue(model.item.releaseDate.isEmpty ? "" : String(model.item.releaseDate.prefix(10)), fallback: "未提供"))
                    if let detail = model.javcosmosDetail {
                        if detail.score > 0 { infoRow("评分", String(format: "%.1f", detail.score)) }
                        if detail.durationMinutes > 0 { infoRow("时长", "\(detail.durationMinutes) 分钟") }
                        if !detail.maker.isEmpty { infoRow("制作片商", detail.maker) }
                        if !detail.series.isEmpty { infoRow("系列", detail.series) }
                        if !detail.titleJa.isEmpty { infoRow("日文原名", detail.titleJa) }
                    }
                    infoRow("数据来源", "javcosmos · LTX 专区")
                    infoRow("播放源", "源站 HLS（不使用 JAV 内置线路）")
                    if model.isLoadingActiveSource {
                        infoRow("当前播放源", "源站 HLS · 解析中…")
                    } else if !model.activeStreams.isEmpty {
                        let quality = model.activeStreams.first?.quality ?? "未知"
                        infoRow("当前播放源", "源站 HLS · \(quality) · \(model.activeStreams.count) 条")
                    } else {
                        infoRow("当前播放源", "源站 HLS · 待解析")
                    }
                    if let magnets = model.javcosmosMagnets {
                        infoRow("磁力", magnets.magnetCount > 0 ? "\(magnets.magnetCount) 条" : "暂无")
                        infoRow("ed2k", magnets.ed2kCount > 0 ? "\(magnets.ed2kCount) 条" : "暂无")
                        if let lock = magnets.ownerLockNotice, !lock.isEmpty {
                            infoRow("主推资源", lock)
                        }
                    } else if model.isLoading {
                        infoRow("磁力 / ed2k", "读取中…")
                    }
                    if let linkError = model.javcosmosLinkError, !linkError.isEmpty {
                        infoRow("链接状态", linkError)
                    }
                } else {
                    infoRow("番号", metadataValue(model.item.code, fallback: "未识别"))
                    infoRow("发行日期", metadataValue(model.item.releaseDate.isEmpty ? "" : String(model.item.releaseDate.prefix(10)), fallback: "未提供"))
                    infoRow("数据来源", "JavRanking")
                    infoRow("播放源", "内置四源（115 云播 / PikPak 为独立按钮，不参与）")
                    infoRow("当前播放源", "\(model.playbackLabel(model.playbackSource)) · \(model.isLoadingActiveSource ? "解析中…" : "\(model.activeStreams.count) 条线路")")

                    if !model.item.synopsis.isEmpty {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("简介")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(TextColor.secondary)
                            Text(model.item.synopsis)
                                .font(.footnote)
                                .foregroundStyle(.primary.opacity(0.86))
                                .lineLimit(expandedSynopsis ? nil : 4)
                                .fixedSize(horizontal: false, vertical: true)
                            if model.item.synopsis.count > 90 {
                                Button(expandedSynopsis ? "收起" : "展开") {
                                    withAnimation(Motion.standard) { expandedSynopsis.toggle() }
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Brand.accentText)
                                .frame(minHeight: 36)
                                .contentShape(Rectangle())
                                .buttonStyle(JavPressStyle())
                            }
                        }
                    } else if model.isLoading && !model.item.detailLoaded {
                        Text("读取中…")
                            .font(.footnote)
                            .foregroundStyle(TextColor.secondary)
                    }
                }
            }
        }
    }

    private func metadataValue(_ value: String, fallback: String) -> String {
        if !value.isEmpty { return value }
        if model.isLoading && !model.item.detailLoaded { return "读取中…" }
        return fallback
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
            Text(label)
                .font(.caption)
                .foregroundStyle(TextColor.secondary)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .font(.footnote.weight(.medium))
                .foregroundStyle(value == "读取中…" ? TextColor.secondary : Color.primary)
                .lineLimit(3)
            Spacer(minLength: 0)
        }
    }

    private var sourceNote: some View {
        Text(model.item.prefersLocalJavPlayback
             ? "LTX精选来自 javcosmos：详情资料、磁力 / ed2k 由本机 javcosmos 客户端解析；播放正片只走源站 prepare → sessions → HLS 回环，不使用 JAV 内置四源，也不展示线路按钮，分片由本机回环网关过滤广告与注入源站请求头。"
             : "JavRanking 负责影片列表、搜索、详情元数据、封面、剧照与源站评论；播放正片按钮只在 JavPlayPro、123AV、JavDay、Jable 四个内置线路之间自动选源，均经本机回环网关注入请求头；115 云播与 PikPak 播放为页面独立按钮，不参与正片选源。")
            .font(.caption2)
            .foregroundStyle(TextColor.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func gateBanner(host: String) -> some View {
        GlassCard(radius: Radius.row, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(spacing: Space.xs) {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(StateColor.warningText)
                    Text("\(host) 需要过门验证")
                        .font(.subheadline.weight(.semibold))
                }
                Text("自动过门未成功。请到「设置 → 过门能力」完成该站点验证，返回后点重试；凭据保存 12 小时。")
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await model.reloadAfterPass() }
                } label: {
                    Label("重新读取", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.onAccentControl)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Brand.accentControl, in: Capsule())
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(JavPressStyle())
            }
        }
    }

    private func playbackErrorCard(_ message: String) -> some View {
        GlassCard(radius: Radius.row, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.xs) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(StateColor.warningText)
                    Text("\(model.playbackSource.displayName) 播放准备失败")
                        .font(.subheadline.weight(.semibold))
                }
                Text(message)
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await model.preparePlayback() }
                } label: {
                    Label("重试", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.onAccentControl)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Brand.accentControl, in: Capsule())
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(JavPressStyle())
            }
        }
    }

    private func loadErrorCard(_ message: String) -> some View {
        GlassCard(radius: Radius.row, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.xs) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(StateColor.warningText)
                    Text("详情读取失败")
                        .font(.subheadline.weight(.semibold))
                }
                Text(message)
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await model.load(force: true) }
                } label: {
                    Label("重新读取", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Brand.onAccentControl)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(Brand.accentControl, in: Capsule())
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(JavPressStyle())
            }
        }
    }
}

// MARK: - 播放线路 / 磁力半屏面板

/// iOS 16+ 半屏 sheet；低版本退回系统默认 sheet。
/// iOS 16.4+ 清掉系统默认不透明底，让面板使用纯液态玻璃材质（不带页面动态背景）。
private struct JavMediumSheetDetent: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content
                .presentationDetents([.fraction(0.82), .large])
                .presentationDragIndicator(.visible)
                .presentationContentInteraction(.scrolls)
                .presentationBackground(Color.clear)
        } else if #available(iOS 16.0, *) {
            content
                .presentationDetents([.fraction(0.82), .large])
                .presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}

/// 线路 / 磁力面板专用背景：只使用液态玻璃。
/// iOS 26+ 用系统 glassEffect(.regular)；低版本用系统 ultraThinMaterial；降低透明度时退回静态底色。
private struct JavSheetGlassBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            SheetSurfaceBackground()
        } else if #available(iOS 26.0, *) {
            Rectangle()
                .fill(Color.clear)
                .glassEffect(.regular, in: Rectangle())
                .ignoresSafeArea()
        } else {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
        }
    }
}

/// 线路半屏面板：只显示 JavPlayPro / 123AV / JavDay / Jable 四个内置播放源、实时可用性与全部线路清晰度；
/// 115 云播与 PikPak 为详情页独立按钮，绝不进入该面板与正片选源列表。
/// 内容放进可滚动 ScrollView，默认 82% 高度并保留 .large 档位；长错误文案独占整行，不再被右侧状态挤压越界。
private struct JavSourceSheet: View {
    @ObservedObject var model: JavDetailModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            JavSheetGlassBackground()

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: Space.xs) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("播放线路")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("按 JavRanking 番号自动检索内置四源；均可用时优先 JavPlayPro；115 云播与 PikPak 使用详情页独立按钮，不参与正片选源")
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .momScaledFont(13, weight: .bold)
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .modifier(JavGlassCircle())
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(JavPressStyle())
                    .accessibilityLabel("关闭线路面板")
                }
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.md)
                .padding(.bottom, Space.sm)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: Space.sm) {
                        ForEach(JavPlaybackSource.primaryOrder) { source in
                            sourceRow(source)
                        }
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.top, Space.xs)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func sourceRow(_ source: JavPlaybackSource) -> some View {
        let state = model.availability(of: source)
        let available: Bool = {
            if case .available = state { return true }
            return false
        }()
        let readyHint: String? = {
            if case .ready(let hint) = state { return hint }
            return nil
        }()
        let lineCount: Int = {
            if case .available(let count) = state { return count }
            return 0
        }()
        let unavailableReason: String? = {
            if case .unavailable(let reason) = state { return reason }
            return nil
        }()
        let probingText: String? = {
            if case .probing(let text) = state { return text }
            return nil
        }()
        let detailMessage: String? = unavailableReason ?? probingText ?? readyHint
        let detailIsError = unavailableReason != nil
        let launchable = available
        let selected = model.playbackSource == source && model.didAutoSelectSource && available
        let qualities = available ? orderedQualities(for: source) : []

        return Button {
            guard launchable else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            model.selectPlaybackSource(source)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: Space.sm) {
                    ZStack {
                        Circle()
                            .fill(selected ? Brand.accentControl : Color.primary.opacity(0.08))
                            .frame(width: 36, height: 36)
                        Image(systemName: selected ? "checkmark" : "play.fill")
                            .momScaledFont(13, weight: .bold)
                            .foregroundStyle(selected ? Brand.onAccentControl : Color.primary.opacity(available ? 0.86 : 0.35))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.playbackLabel(source))
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(source.shortDetail)
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    .layoutPriority(1)

                    Spacer(minLength: 6)

                    statusView(state: state, lineCount: lineCount)
                        .fixedSize(horizontal: true, vertical: false)
                }

                if let detailMessage, !detailMessage.isEmpty {
                    Text(detailMessage)
                        .font(.caption2)
                        .foregroundStyle(detailIsError ? Color.red.opacity(0.90) : TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 48)
                }

                if available, !qualities.isEmpty {
                    Text("清晰度：" + qualities.joined(separator: " · "))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Brand.accentText)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 48)
                }
            }
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                    .stroke(
                        selected ? Brand.accent.opacity(0.90) : Color.primary.opacity(0.08),
                        lineWidth: selected ? 1.2 : 0.6
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        }
        .buttonStyle(JavPressStyle(scale: 0.985))
        .disabled(!launchable)
        .accessibilityLabel("\(source.displayName)，\(statusAccessibilityText(state: state, lineCount: lineCount))，清晰度 \(qualities.joined(separator: "、"))")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var selectedMarkColor: Color {
        Brand.onAccent
    }

    /// 当前播放源全部线路的去重清晰度，按线路顺序展示；不再显示「自动」。
    private func orderedQualities(for source: JavPlaybackSource) -> [String] {
        guard let streams = model.streamsBySource[source], !streams.isEmpty else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        for stream in streams {
            let raw = stream.displayQuality.trimmingCharacters(in: .whitespacesAndNewlines)
            let placeholder = model.probingQualitySources.contains(source) ? "探测中…" : "未知"
            let quality = (raw.isEmpty || raw == "自动" || raw == "未知") ? placeholder : raw
            if seen.insert(quality).inserted { result.append(quality) }
        }
        return result.isEmpty ? ["未知"] : result
    }

    @ViewBuilder
    private func statusView(state: JavDetailModel.SourceAvailability, lineCount: Int) -> some View {
        switch state {
        case .probing:
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(Brand.accentText)
                Text("准备中")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(TextColor.secondary)
                    .lineLimit(1)
            }
        case .ready:
            HStack(spacing: 4) {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.accentText)
                Text("点击启动")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.accentText)
                    .lineLimit(1)
            }
        case .available:
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(StateColor.successText)
                    Text("可用")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(StateColor.successText)
                        .lineLimit(1)
                }
                Text("\(lineCount) 条线路")
                    .font(.caption2)
                    .foregroundStyle(TextColor.secondary)
                    .lineLimit(1)
            }
        case .unavailable:
            HStack(spacing: 4) {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(StateColor.errorText)
                Text("不可用")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(StateColor.errorText)
                    .lineLimit(1)
            }
        }
    }

    private func statusAccessibilityText(state: JavDetailModel.SourceAvailability, lineCount: Int) -> String {
        switch state {
        case .probing(let text): return text
        case .ready(let hint): return "可启动，\(hint)"
        case .available: return "可用，\(lineCount) 条线路"
        case .unavailable(let reason): return "不可用，\(reason)"
        }
    }
}

// MARK: - 封面高斯模糊背景

/// 详情背景：直接取当前封面的高斯模糊（与黄果详情一致），
/// 不再使用与内容无关的纯色底。
private struct JavBlurredCoverBackground: View {
    let urlString: String
    let source: JavSourceKind

    @Environment(\.colorScheme) private var scheme
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                DynamicBackground()

                if let image, !privacyMode {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .blur(radius: 44)
                        .scaleEffect(1.10)
                        .opacity(scheme == .dark ? 0.24 : 0.18)
                }

                // 只保留轻微压暗层保证正文可读，不遮住动态背景。
                Rectangle()
                    .fill(Color(uiColor: .systemBackground))
                    .opacity(scheme == .dark ? 0.30 : 0.36)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: urlString) {
            guard !urlString.isEmpty else {
                image = nil
                return
            }
            if let cached = JavImageLoader.shared.cachedImage(for: urlString) {
                image = cached
                return
            }
            let headers = JavService.shared.coverHeaders(for: source)
            image = await JavImageLoader.shared.loadImage(urlString: urlString, headers: headers)
        }
    }
}

// MARK: - 播放器下拉退出专属 zoom

/// 播放器宿主：系统 zoom 目的页必须从推出开始就稳定挂载。
/// 若等下拉结束才切换 modifier，视图身份会在 pop 前变化，`.navigationTransition(.zoom)` 来不及安装。
/// 现在下拉退出、关闭按钮、左缘返回统一由系统原生 zoom pop 收回到 `jav-player` 源胶囊。
private struct JavPlayerHost: View {
    let request: JavPlaybackRequest
    let zoomNamespace: Namespace.ID
    let onDismiss: () -> Void

    var body: some View {
        JavPlayerView(
            item: request.item,
            streams: request.streams,
            onPullDownDismiss: {
                DispatchQueue.main.async {
                    onDismiss()
                }
            }
        )
        .momZoomDestination(id: "jav-player", in: zoomNamespace)
    }
}

// MARK: - 标签流式布局

private struct FlowTagRow: View {
    let tags: [String]

    var body: some View {
        if #available(iOS 16.0, *) {
            JavTagFlow(spacing: 6) {
                ForEach(tags, id: \.self) { tag in
                    tagChip(tag)
                }
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        tagChip(tag)
                    }
                }
            }
        }
    }

    private func tagChip(_ tag: String) -> some View {
        Text(tag)
            .font(.caption.weight(.medium))
            .foregroundStyle(.primary.opacity(0.86))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.07), in: Capsule())
    }
}

@available(iOS 16.0, *)
private struct JavTagFlow<Content: View>: View {
    var spacing: CGFloat
    var content: Content

    init(spacing: CGFloat, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        JavFlowLayout(spacing: spacing) {
            content
        }
    }
}

@available(iOS 16.0, *)
private struct JavFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
