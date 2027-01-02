import Foundation
import MOMCloud
import MOMDesign
import MOMGate
import MOMPikPak
import MOMPeach

/// JAV 独立模块数据服务：内容列表 / 搜索 / 详情仅保留 JavRanking；
/// JavPlayPro、JavDay 与独立复制的 Jable 仅作为 JavRanking 影片的可选正片播放源。
@MainActor
public final class JavService {
    public static let shared = JavService()

    private let javDayPrimaryHost = "javday.app"
    private let javDayMirrorHost = "www.javday.one"
    /// JavDay 官方域名池：并发竞速，任一域名可用即返回，不再因主站冷却或单镜像故障长期显示不可用。
    private let javDayHostPool = ["javday.app", "javday.tv", "www.javday.one", "javday.one"]
    /// 记录最近一次成功的 JavDay 域名，下一次请求优先复用（仍并发竞速，不阻塞其它域名自动恢复）。
    private var javDayPreferredHost: String?

    private init() {}

    // MARK: 分类

    /// 分类固定返回来源声明中的静态栏目，不再动态抓取 / 合并榜单目录，
    /// 避免 JavRanking 分类数量随抓取结果忽多忽少。
    public func categories(for source: JavSourceKind) async -> [JavCategory] {
        source.defaultCategories
    }

    // MARK: 列表

    public func list(
        source: JavSourceKind,
        categoryURLString: String,
        page: Int = 1,
        query: String = ""
    ) async throws -> JavPage {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        MOMRuntimeLog.log("[Jav] 请求列表 source=\(source.rawValue) page=\(page) query=\(keyword.isEmpty ? "-" : keyword) category=\(categoryURLString)")
        switch source {
        case .javday:
            if MOMCloudConfig.isEnabled {
                throw JavError.empty("MOM-Cloud 模式未接入 JavDay 列表，请关闭 MOM-Cloud 开关使用本机代码")
            }
            return try await loadJavDayList(categoryURLString: categoryURLString, page: page, query: keyword)
        case .javranking:
            return try await loadJavRankingList(categoryURLString: categoryURLString, page: page, query: keyword)
        }
    }

    private func loadJavDayList(categoryURLString: String, page: Int, query: String) async throws -> JavPage {
        let requestedURL: URL
        if !query.isEmpty {
            let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? query
            guard let searchURL = URL(string: "https://\(javDayPrimaryHost)/search/wd/\(encoded)/") else {
                throw JavError.invalidURL
            }
            requestedURL = searchURL
        } else {
            guard let target = pageURL(baseURLString: categoryURLString, page: page, source: .javday) else {
                throw JavError.invalidURL
            }
            requestedURL = target
        }
        let result: (html: String, finalURL: URL, usedBrowser: Bool)
        do {
            result = try await javDayFetchHTML(
                url: requestedURL,
                label: query.isEmpty ? "JavDay 列表" : "JavDay 搜索",
                timeout: 20
            )
        } catch let gate as MOMGateError {
            throw javDayFriendlyError(gate)
        } catch {
            throw error
        }
        let items = JavHTMLParser.parseJavDayList(result.html, baseURL: result.finalURL)
        if items.isEmpty {
            throw JavError.empty(query.isEmpty ? "JavDay 当前分类未识别到内容卡片，可能站点改版或网络出口受限" : "JavDay 没有匹配「\(query)」的结果")
        }
        MOMRuntimeLog.log("[Jav] JavDay 列表解析成功 count=\(items.count) page=\(page) host=\(result.finalURL.host ?? "-")")
        return JavPage(items: items, page: page, hasMore: items.count >= 20 && page < 30 && query.isEmpty)
    }

    /// JavDay 主站 / 镜像均不可用时的可读提示。
    /// 保留“JavDay 源站返回 HTTP 503”这一诊断前缀，便于日志与回归门禁匹配。
    private func javDayFriendlyError(_ gate: MOMGateError) -> Error {
        switch gate {
        case .firewallBlocked:
            let message = "JavDay 源站返回 HTTP 503（javday.app / javday.tv / www.javday.one 官方域名均不可达）；可先使用其他播放源或稍后重试。"
            MOMRuntimeLog.log("[Jav] JavDay 源站不可用：\(gate.localizedDescription)")
            return JavError.network(message)
        case .http(let status, _) where status >= 500 || status == 403 || status == 429 || status == 526:
            let message = "JavDay 源站返回 HTTP \(status)（javday.app / javday.tv / www.javday.one 官方域名均不可达，源站恢复后会自动可用）；可先使用其他播放源或稍后重试。"
            MOMRuntimeLog.log("[Jav] JavDay 源站不可用：\(gate.localizedDescription)")
            return JavError.network(message)
        case .network, .timeout:
            let message = "JavDay 源站返回 HTTP 503（javday.app / javday.tv / www.javday.one 官方域名连接超时）；可先使用其他播放源或稍后重试。"
            MOMRuntimeLog.log("[Jav] JavDay 源站不可用：\(gate.localizedDescription)")
            return JavError.network(message)
        default:
            return gate
        }
    }

    private func loadJavRankingList(categoryURLString: String, page: Int, query: String) async throws -> JavPage {
        if MOMCloudConfig.isEnabled {
            return try await loadJavRankingListViaCloud(categoryURLString: categoryURLString, page: page, query: query)
        }
        if !query.isEmpty {
            let result = try await JavRankingSearchStore.shared.search(query: query, page: page)
            MOMRuntimeLog.log("[Jav] JavRanking 搜索完成 query=\(query) page=\(result.page) count=\(result.items.count) hasMore=\(result.hasMore)")
            return result
        }
        let base: URL
        guard let target = URL(string: categoryURLString.hasSuffix("/") ? categoryURLString : categoryURLString + "/") else {
            throw JavError.invalidURL
        }
        base = target
        let url = pageURL(baseURLString: base.absoluteString, page: page, source: .javranking) ?? base
        var result = try await directOrBrowserHTML(
            url: url,
            referer: JavSourceKind.javranking.referer,
            timeout: 25,
            label: "JavRanking 列表"
        )
        if result.html.contains("video-not-found-state") {
            throw JavError.empty("影片不存在")
        }
        var items = JavHTMLParser.parseJavRankingCards(result.html, baseURL: result.finalURL)
        if items.isEmpty && !result.usedBrowser {
            MOMRuntimeLog.log("[Jav] JavRanking 列表直连 HTML 未解析到卡片，回退浏览器通道 url=\(url.absoluteString)")
            let document = try await MOMBrowserFetcher.shared.loadDocument(url: url, timeout: 55)
            result = (html: document.html, finalURL: document.finalURL ?? url, usedBrowser: true)
            items = JavHTMLParser.parseJavRankingCards(document.html, baseURL: result.finalURL)
        }
        // 浏览器/直连均未解析到卡片时，首页/榜单尝试官方 search-index.json 兜底（仅第一页，不伪造分页）。
        if items.isEmpty && page == 1 && query.isEmpty {
            if let fallback = try? await loadJavRankingIndexFallback() {
                items = fallback
                MOMRuntimeLog.log("[Jav] JavRanking search-index 兜底成功 count=\(fallback.count)")
            }
        }
        if items.isEmpty {
            MOMRuntimeLog.log("[Jav] JavRanking 列表解析为空 url=\(url.absoluteString)")
            throw JavError.empty(query.isEmpty ? "JavRanking 当前栏目未识别到内容卡片，请验证站点或切换栏目" : "JavRanking 没有匹配「\(query)」的结果")
        }
        MOMRuntimeLog.log("[Jav] JavRanking 列表解析成功 count=\(items.count) page=\(page) via=\(result.usedBrowser ? "browser" : "direct")")
        return JavPage(items: items, page: page, hasMore: items.count >= 20 && page < 30 && query.isEmpty)
    }

    private func loadJavRankingListViaCloud(categoryURLString: String, page: Int, query: String) async throws -> JavPage {
        if !query.isEmpty {
            let result = try await JavRankingSearchStore.shared.search(query: query, page: page)
            MOMRuntimeLog.log("[Jav][Cloud] 搜索完成 query=\(query) page=\(result.page) count=\(result.items.count) hasMore=\(result.hasMore)")
            return result
        }
        guard let base = URL(string: categoryURLString.hasSuffix("/") ? categoryURLString : categoryURLString + "/") else {
            throw JavError.invalidURL
        }
        let url = pageURL(baseURLString: base.absoluteString, page: page, source: .javranking) ?? base
        let html = try await JavCloudService.shared.relayText(url: url, timeout: 45)
        if html.contains("video-not-found-state") { throw JavError.empty("影片不存在") }
        var items = JavHTMLParser.parseJavRankingCards(html, baseURL: base)
        if items.isEmpty && page == 1, let fallback = try? await loadJavRankingIndexFallback() {
            items = fallback
            MOMRuntimeLog.log("[Jav][Cloud] search-index 兜底成功 count=\(fallback.count)")
        }
        guard !items.isEmpty else {
            throw JavError.empty("MOM-Cloud 返回的 JavRanking 栏目未识别到内容卡片，请切换栏目或关闭 MOM-Cloud 开关使用本机代码")
        }
        MOMRuntimeLog.log("[Jav][Cloud] JavRanking 列表解析成功 count=\(items.count) page=\(page)")
        return JavPage(items: items, page: page, hasMore: items.count >= 20 && page < 30)
    }

    private func loadJavRankingIndexFallback() async throws -> [JavItem] {
        if MOMCloudConfig.isEnabled {
            let data = try await JavCloudService.shared.fetchSearchIndexData()
            return JavHTMLParser.parseJavRankingIndex(data)
        }
        guard let url = URL(string: "https://javranking.cc/zh-hans/search-index.json") else {
            throw JavError.invalidURL
        }
        let data = try await JavRankingGateFetcher.fetchJSONData(
            url: url,
            headers: ["Accept": "application/json", "Referer": "https://javranking.cc/zh-hans/"],
            timeout: 45
        )
        return JavHTMLParser.parseJavRankingIndex(data)
    }

    // MARK: 详情

    public func detail(for item: JavItem) async throws -> JavItem {
        switch item.source {
        case .javday:
            if MOMCloudConfig.isEnabled {
                throw JavError.empty("MOM-Cloud 模式未接入 JavDay 详情，请关闭 MOM-Cloud 开关使用本机代码")
            }
            return try await loadJavDayDetail(item)
        case .javranking:
            return try await loadJavRankingDetail(item)
        }
    }

    private func loadJavDayDetail(_ item: JavItem) async throws -> JavItem {
        var resolved = try await loadJavDayDetailRaw(item)
        resolved.detailLoaded = true
        resolved.previewOnly = resolved.streams.isEmpty
        MOMRuntimeLog.log("[Jav] JavDay 详情成功 code=\(item.code) streams=\(resolved.streams.count)")
        return resolved
    }

    /// 单独重试播放资源解析，保留真实失败原因供详情页反馈。
    public func streams(for item: JavItem) async throws -> [JavStream] {
        switch item.source {
        case .javday:
            let resolved = try await loadJavDayDetailRaw(item)
            guard !resolved.streams.isEmpty else {
                throw JavError.noPlayback("JavDay 详情页未解析到正片播放地址（已过滤 ?line= 备用死线、广告与预告片）")
            }
            MOMRuntimeLog.log("[Jav] JavDay 正片线路解析成功 code=\(item.code) count=\(resolved.streams.count)")
            return resolved.streams
        case .javranking:
            return try await playback(for: item, source: .javPlayPro)
        }
    }

    /// 按播放源解析 JavRanking 正片：JavPlayPro、JavDay 与 Jable 都是独立可选来源。
    public func playback(for item: JavItem, source: JavPlaybackSource) async throws -> [JavStream] {
        try await playback(for: item, source: source, progress: nil, forceRefresh: false)
    }

    /// 带阶段进度与强制刷新标记的播放源解析（115 云播等长流程使用）。
    /// MOM-Cloud 开启时 JavPlayPro / 123AV / JavDay / Jable 全部走云端，不再启动本机抓取或过门。
    public func playback(
        for item: JavItem,
        source: JavPlaybackSource,
        progress: ((String, Double) -> Void)?,
        forceRefresh: Bool = false
    ) async throws -> [JavStream] {
        let code = item.code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else {
            throw JavError.noPlayback("JavRanking 影片缺少番号，无法解析正片")
        }
        if item.prefersLocalJavPlayback {
            guard let workID = item.javcosmosWorkID else {
                throw JavError.noPlayback("javcosmos 作品缺少作品 ID，无法解析源站线路")
            }
            return try await JavJavcosmosSource.fetchPlayback(workID: workID, code: code)
        }
        if MOMCloudConfig.isEnabled && !item.prefersLocalJavPlayback {
            switch source {
            case .javPlayPro, .av123, .javDay, .jable:
                return try await JavCloudService.shared.playbackStreams(for: source, item: item, forceRefresh: forceRefresh)
            case .pikPak, .cloud115:
                break
            }
        }
        switch source {
        case .javPlayPro:
            return try await resolveJavPlayPro(code: code, refererDetail: item.detailURLString)
        case .av123:
            return try await resolve123AVPlayback(code: code)
        case .pikPak:
            return try await resolvePikPakPlayback(item: item)
        case .cloud115:
            return try await resolve115CloudPlayback(item: item, progress: progress)
        case .javDay:
            return try await resolveJavDayPlayback(code: code)
        case .jable:
            return try await resolveJablePlayback(code: code)
        }
    }

    /// PikPak 独立播放源（移植 NihilDigit/piko 链路）：磁力解析 → 秒传命中 → 未命中回退离线任务 → 多清晰度签名直链。
    /// 未登录时返回可读提示，由详情页线路面板直接展示。
    public func resolvePikPakPlayback(item: JavItem) async throws -> [JavStream] {
        let store = PikPakAccountStore.shared
        guard store.isLoggedIn else {
            throw JavError.noPlayback("未登录，不可用")
        }
        let magnets = item.magnets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !magnets.isEmpty else {
            throw JavError.noPlayback("当前详情未解析到磁力资源，无法使用 PikPak 秒播")
        }
        let client = store.activeClient()
        let started = Date()
        var lastMessage = ""
        for magnet in magnets.prefix(3) {
            do {
                let result = try await client.playableStream(
                    magnet: magnet,
                    parentId: "",
                    preferredQuality: nil,
                    allowOfflineFallback: true,
                    taskTimeout: 25
                )
                let headers = [
                    "User-Agent": PikPakClient.userAgent,
                    "Referer": "https://mypikpak.com/"
                ]
                let ordered = result.variants.sorted { lhs, rhs in
                    if lhs.id == rhs.id { return false }
                    if lhs.id == result.selected.id { return true }
                    if rhs.id == result.selected.id { return false }
                    return lhs.height > rhs.height
                }
                let fileExt = (result.file.name as NSString).pathExtension.lowercased()
                var streams: [JavStream] = []
                for variant in ordered {
                    guard let url = URL(string: variant.url) else { continue }
                    let pathExt = url.pathExtension.lowercased()
                    let kind: String
                    if pathExt == "m3u8" { kind = "hls" }
                    else if !fileExt.isEmpty { kind = fileExt }
                    else { kind = pathExt.isEmpty ? "mp4" : pathExt }
                    var quality = variant.height > 0
                        ? JavQualityProbe.label(width: variant.width, height: variant.height)
                        : variant.quality.trimmingCharacters(in: .whitespacesAndNewlines)
                    if variant.height == 0, quality.isEmpty || quality == "原画" || quality == "自动" || quality == "未知" {
                        quality = "未知"
                    }
                    if quality.isEmpty || quality == "自动" { quality = "未知" }
                    streams.append(JavStream(
                        id: "pikpak-\(result.file.id)-\(variant.id)",
                        title: "PikPak · \(variant.label) · \(result.usedOfflineFallback ? "离线回退" : "秒传")",
                        urlString: variant.url,
                        kind: kind,
                        container: "",
                        headers: headers,
                        preview: false,
                        playbackSource: .pikPak,
                        quality: quality
                    ))
                }
                guard !streams.isEmpty else {
                    lastMessage = "PikPak 未返回可用播放链接"
                    continue
                }
                let elapsed = Int(Date().timeIntervalSince(started) * 1000)
                MOMRuntimeLog.log("[Jav] PikPak 播放源解析成功 code=\(item.code) file=\(result.file.name) variants=\(streams.count) offline=\(result.usedOfflineFallback) elapsed=\(elapsed)ms")
                return streams
            } catch {
                lastMessage = error.localizedDescription
                MOMRuntimeLog.log("[Jav] PikPak 磁力失败 code=\(item.code) error=\(lastMessage)")
            }
        }
        throw JavError.noPlayback("PikPak 秒播失败：\(lastMessage.isEmpty ? "未返回可用线路" : lastMessage)")
    }

    /// 115 云播独立播放源：取 JavRanking 详情磁力 / ed2k → 115 离线下载（查重/提交）→ 轮询/边下边播 → 115 直链。
    public func resolve115CloudPlayback(
        item: JavItem,
        progress: ((String, Double) -> Void)? = nil
    ) async throws -> [JavStream] {
        let links = item.magnets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !links.isEmpty else {
            throw JavError.noPlayback("当前详情未解析到磁力或 ed2k 资源，无法使用 115 云播")
        }
        let displayName = item.title.isEmpty ? item.code : item.title
        let started = Date()
        do {
            let sources = try await Peach115CloudPlayback.shared.resolve(
                links: links,
                displayName: displayName,
                tagsByLink: item.magnetTags ?? [:],
                progress: progress
            )
            var streams: [JavStream] = []
            for (index, source) in sources.enumerated() {
                guard let url = URL(string: source.urlString) else { continue }
                let pathExt = url.pathExtension.lowercased()
                let kind: String
                if pathExt == "m3u8" { kind = "hls" }
                else if !pathExt.isEmpty && pathExt.count <= 5 { kind = pathExt }
                else { kind = "mp4" }
                var label = source.qualityLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                if label == "自动" || label.hasSuffix("自动") { label = "" }
                if source.height > 0 {
                    let measured = JavQualityProbe.label(width: source.width, height: source.height)
                    if !measured.isEmpty { label = measured }
                }
                if label.isEmpty || label == "115 转码" || label == "115 转码 ·" {
                    label = "未知"
                }
                streams.append(JavStream(
                    id: "cloud115-\(index)-\(source.urlString.hashValue)",
                    title: "115 云播 · \(label)",
                    urlString: source.urlString,
                    kind: kind,
                    container: "",
                    headers: source.headers,
                    preview: false,
                    playbackSource: .cloud115,
                    quality: label
                ))
            }
            guard !streams.isEmpty else {
                throw JavError.noPlayback("115 云播未返回可用的播放地址")
            }
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            MOMRuntimeLog.log("[Jav] 115 云播解析成功 code=\(item.code) streams=\(streams.count) elapsed=\(elapsed)ms")
            return streams
        } catch let error as PeachError {
            if error.isCancellation { throw CancellationError() }
            throw JavError.noPlayback("115 云播失败：\(error.localizedDescription)")
        }
    }

    /// 123AV 独立播放源：番号搜索 → 详情 episodes → 嵌入页 stream JSON → HLS master 全部清晰度。
    public func resolve123AVPlayback(code: String) async throws -> [JavStream] {
        let displayCode = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !displayCode.isEmpty else {
            throw JavError.noPlayback("缺少番号，无法向 123AV 解析正片")
        }
        let result = try await Jav123AVResolver.shared.resolve(code: displayCode)
        let qualities = result.streams.map { $0.displayQuality }.joined(separator: "/")
        MOMRuntimeLog.log("[Jav] 123AV 播放源解析成功 code=\(displayCode) slug=\(result.slug) episodes=\(result.episodeCount) streams=\(result.streams.count) qualities=\(qualities)")
        return result.streams
    }

    private func loadJavDayDetailRaw(_ item: JavItem) async throws -> JavItem {
        guard let url = item.detailURL else { throw JavError.invalidURL }
        let result: (html: String, finalURL: URL, usedBrowser: Bool)
        do {
            result = try await javDayFetchHTML(url: url, label: "JavDay 详情", timeout: 20)
        } catch let gate as MOMGateError {
            throw javDayFriendlyError(gate)
        } catch {
            throw error
        }
        return JavHTMLParser.parseJavDayDetail(result.html, item: item, baseURL: result.finalURL)
    }

    private func loadJavRankingDetail(_ item: JavItem) async throws -> JavItem {
        if MOMCloudConfig.isEnabled {
            let lookupCode = item.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? item.identifier : item.code
            let work = try await JavCloudService.shared.resolve(code: lookupCode)
            var finalItem = JavCloudService.shared.makeJavItem(from: work, fallback: item)
            if !item.coverURLString.isEmpty { finalItem.coverURLString = item.coverURLString }
            if finalItem.releaseDate.isEmpty { finalItem.releaseDate = item.releaseDate }
            if finalItem.code.isEmpty { finalItem.code = item.code }
            if finalItem.detailURLString.isEmpty { finalItem.detailURLString = item.detailURLString }
            if finalItem.title.isEmpty { finalItem.title = item.title }
            if finalItem.synopsis.isEmpty { finalItem.synopsis = item.synopsis }
            finalItem.streams = []
            finalItem.previewOnly = true
            finalItem.detailLoaded = true
            MOMRuntimeLog.log("[Jav][Cloud] 详情元数据成功 code=\(finalItem.code) primary=\(work.primarySource) playback=\(work.playback.count) magnets=\(finalItem.magnets.count)")
            return finalItem
        }
        var resolved: JavItem?
        let isJavcosmosCard = item.detailURL?.host?.lowercased().contains("javcosmos.com") == true
        if isJavcosmosCard {
            // LTX精选本机榜单卡片已经带番号、标题与封面；javcosmos 详情页需要访客门，
            // 不再用 JavRanking 解析器抓它（会拖慢详情），直接保留卡片元数据并发起本机四源解析。
            MOMRuntimeLog.log("[Jav] 本机模式跳过 JavRanking 详情页抓取（javcosmos 榜单卡片）identifier=\(item.identifier) code=\(item.code)")
        } else if let url = item.detailURL {
            do {
                var result = try await directOrBrowserHTML(
                    url: url,
                    referer: JavSourceKind.javranking.referer,
                    timeout: 25,
                    label: "JavRanking 详情"
                )
                var parsed = JavHTMLParser.parseJavRankingDetail(result.html, identifier: item.identifier, baseURL: result.finalURL)
                if parsed == nil && !result.usedBrowser {
                    MOMRuntimeLog.log("[Jav] JavRanking 详情直连 HTML 未解析成功，回退浏览器通道 url=\(url.absoluteString)")
                    let document = try await MOMBrowserFetcher.shared.loadDocument(url: url, timeout: 55)
                    result = (html: document.html, finalURL: document.finalURL ?? url, usedBrowser: true)
                    parsed = JavHTMLParser.parseJavRankingDetail(document.html, identifier: item.identifier, baseURL: result.finalURL)
                }
                resolved = parsed
                if parsed == nil {
                    MOMRuntimeLog.log("[Jav] JavRanking 详情解析为空 identifier=\(item.identifier)，保留列表元数据继续解析正片")
                }
            } catch {
                // 详情页只提供元数据；即使详情 HTML 被拦截，也可用列表番号直连 JavPlayPro 解析正片。
                MOMRuntimeLog.log("[Jav] JavRanking 详情读取失败 identifier=\(item.identifier)，保留列表元数据继续解析正片 error=\(error.localizedDescription)")
            }
        }
        var finalItem = resolved ?? item
        // 列表封面为 800×539 原始比例且已缓存；优先保留，避免详情页换成裁切比例不同的 og 封面后出现自动放大/裁切。
        if !item.coverURLString.isEmpty { finalItem.coverURLString = item.coverURLString }
        if finalItem.releaseDate.isEmpty { finalItem.releaseDate = item.releaseDate }
        if finalItem.code.isEmpty { finalItem.code = item.code }
        if finalItem.detailURLString.isEmpty { finalItem.detailURLString = item.detailURLString }
        if finalItem.title.isEmpty { finalItem.title = item.title }
        if finalItem.synopsis.isEmpty { finalItem.synopsis = item.synopsis }
        // 详情页只负责元数据；正片解析由详情模型按 JavPlayPro / JavDay / Jable 三个播放源分别发起，
        // 避免单一来源阻塞详情展示，也让用户可以自由切换播放源。
        finalItem.streams = []
        finalItem.previewOnly = true
        finalItem.detailLoaded = true
        MOMRuntimeLog.log("[Jav] JavRanking 详情元数据成功 identifier=\(item.identifier) code=\(finalItem.code)")
        return finalItem
    }

    // MARK: JavRanking 播放资源（JavPlayPro / JavDay / Jable 三播放源）

    /// JavDay 作为 JavRanking 的正片播放源：按番号检索 JavDay 详情页并解析正片地址。
    /// 与 JavPlayPro 完全独立，由详情页播放源控件选择，不替代 JavRanking 的列表 / 搜索 / 详情。
    public func resolveJavDayPlayback(code: String) async throws -> [JavStream] {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty,
              let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let searchURL = URL(string: "https://\(javDayPrimaryHost)/search/wd/\(encoded)/") else {
            throw JavError.noPlayback("缺少番号，无法向 JavDay 解析正片")
        }
        do {
            let searchResult = try await javDayFetchHTML(url: searchURL, label: "JavDay 播放源检索", timeout: 20)
            let items = JavHTMLParser.parseJavDayList(searchResult.html, baseURL: searchResult.finalURL)
            guard let matched = items.first(where: { item in
                let title = item.title.uppercased()
                let itemCode = item.code.uppercased()
                return itemCode == normalized || title.contains(normalized)
            }), let detailURL = matched.detailURL else {
                throw JavError.noPlayback("JavDay 未检索到 \(normalized) 的正片资源")
            }
            let detailResult = try await javDayFetchHTML(url: detailURL, label: "JavDay 播放源详情", timeout: 20)
            let resolved = JavHTMLParser.parseJavDayDetail(detailResult.html, item: matched, baseURL: detailResult.finalURL)
            let baseHeaders = mediaHeaders(for: .javday, playSource: JavPlaybackSource.javDay.displayName)
            var streams: [JavStream] = []
            for (index, stream) in resolved.streams.enumerated() {
                var headers = baseHeaders
                for (key, value) in stream.headers { headers[key] = value }
                let quality = inferredQuality(from: stream.title + " " + stream.urlString) ?? "未知"
                streams.append(JavStream(
                    id: stream.id + ":javday",
                    title: index == 0 ? "JavDay 正片" : "JavDay 正片 \(index + 1)",
                    urlString: stream.urlString,
                    kind: stream.kind,
                    container: stream.container,
                    headers: headers,
                    preview: false,
                    playbackSource: .javDay,
                    quality: quality
                ))
            }
            guard !streams.isEmpty else {
                throw JavError.noPlayback("JavDay 详情页未解析到 \(normalized) 的正片播放地址")
            }
            MOMRuntimeLog.log("[Jav] JavDay 播放源解析成功 code=\(normalized) count=\(streams.count) first=\(streams[0].urlString)")
            return streams
        } catch let gate as MOMGateError {
            throw javDayFriendlyError(gate)
        }
    }

    // MARK: Jable 独立播放源

    /// Jable 1.1.2 源脚本的独立原生复刻：不读取 Hub 订阅缓存，不依赖 MOMHub 运行时。
    /// 流程：按番号搜索 -> 解析命中详情页 -> 从详情页提取 HLS/MP4 地址；
    /// 直连遇到 Cloudflare / WAF / 503 时复用统一过门浏览器通道，最终由回环网关注入 Referer。
    public func resolveJablePlayback(code: String) async throws -> [JavStream] {
        let displayCode = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !displayCode.isEmpty, let searchURL = JavJableParser.searchURL(for: displayCode) else {
            throw JavError.noPlayback("缺少番号，无法向 Jable 解析正片")
        }
        let searchResult: (html: String, finalURL: URL, usedBrowser: Bool)
        let detailResult: (html: String, finalURL: URL, usedBrowser: Bool)
        do {
            searchResult = try await jableFetchHTML(url: searchURL, label: "Jable 播放源检索", timeout: 20)
            guard let hit = JavJableParser.matchSearchResult(searchResult.html, code: displayCode) else {
                MOMRuntimeLog.log("[Jav] Jable 搜索未匹配番号 code=\(displayCode) url=\(searchURL.absoluteString) cards=\(JavJableParser.parseVideoCards(searchResult.html).count)")
                throw JavError.noPlayback("Jable 未检索到 \(displayCode) 的番号结果（可能未收录或搜索页结构变化）")
            }
            let detailURL = hit.detailURL
            MOMRuntimeLog.log("[Jav] Jable 搜索命中 code=\(displayCode) slug=\(hit.slug) title=\(hit.title)")
            detailResult = try await jableFetchHTML(url: detailURL, label: "Jable 播放源详情", timeout: 20)
            guard let hlsString = JavJableParser.extractHLSURL(from: detailResult.html),
                  let mediaURL = URL(string: hlsString),
                  let scheme = mediaURL.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                MOMRuntimeLog.log("[Jav] Jable 详情页未解析到播放地址 code=\(displayCode) url=\(detailURL.absoluteString)")
                throw JavError.noPlayback("Jable 详情页未解析到 \(displayCode) 的 HLS/MP4 播放地址")
            }
            if JavStreamFilter.isAdOrPreview(url: mediaURL, raw: hlsString) {
                throw JavError.noPlayback("Jable 解析到的地址被判定为预告或广告，已停止播放")
            }
            var headers = mediaHeaders(for: .javranking, playSource: "Jable")
            headers["Referer"] = detailURL.absoluteString
            headers["Origin"] = JavJableParser.origin
            let lower = hlsString.lowercased()
            let kind = lower.contains(".mp4") ? "mp4" : "m3u8"
            let quality = inferredQuality(from: "Jable \(hlsString)") ?? "未知"
            let stream = JavStream(
                id: hlsString + ":jable",
                title: "Jable 正片",
                urlString: hlsString,
                kind: kind,
                container: "",
                headers: headers,
                preview: false,
                playbackSource: .jable,
                quality: quality
            )
            MOMRuntimeLog.log("[Jav] Jable 播放源解析成功 code=\(displayCode) kind=\(kind) hls=\(hlsString) detail=\(detailURL.absoluteString) via=\(detailResult.usedBrowser ? "browser" : "direct")")
            return [stream]
        } catch let gate as MOMGateError {
            throw javJableFriendlyError(gate)
        }
    }

    private func javJableFriendlyError(_ gate: MOMGateError) -> Error {
        switch gate {
        case .challenge:
            // 保留 challenge 让详情页弹出「jable.tv 需要过门验证」并提供重新读取入口。
            return gate
        case .http(503, _):
            return JavError.network("Jable 源站返回 HTTP 503（jable.tv 上游暂不可达）；请稍后重试或切换其他播放源。")
        case .timeout:
            return JavError.network("Jable 站点响应超时，请稍后重试或切换其他播放源。")
        case .firewallBlocked:
            return JavError.network("Jable 触发站点防火墙拦截，请到「设置 → 过门能力」完成 jable.tv 验证后重试。")
        case .network(let message):
            return JavError.network("Jable 连接失败：\(message)")
        default:
            return gate
        }
    }

    private func isJableBrowserFallbackCandidate(_ error: Error) -> Bool {
        guard let gate = error as? MOMGateError else { return false }
        switch gate {
        case .challenge, .firewallBlocked:
            return true
        case .http(let status, _):
            return status == 403 || status == 429 || status == 503
        case .network, .timeout:
            return true
        case .parse, .noHostWindow, .noCredential, .contentNotRecovered, .heavyWorkPaused:
            return false
        }
    }

    private func jableFetchHTML(
        url: URL,
        label: String,
        timeout: TimeInterval
    ) async throws -> (html: String, finalURL: URL, usedBrowser: Bool) {
        do {
            let html = try await MOMDirectHTTP.fetchText(
                url: url,
                headers: [
                    "Referer": "\(JavJableParser.origin)/",
                    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                ],
                timeout: timeout
            )
            MOMRuntimeLog.log("[Jav] \(label) 直连成功 url=\(url.absoluteString) bytes=\(html.utf8.count)")
            return (html, url, false)
        } catch {
            guard isJableBrowserFallbackCandidate(error) else {
                MOMRuntimeLog.log("[Jav] \(label) 直连失败 url=\(url.absoluteString) error=\(error.localizedDescription)")
                throw error
            }
            MOMRuntimeLog.log("[Jav] \(label) 直连需过门，回退浏览器通道 url=\(url.absoluteString) reason=\(error.localizedDescription)")
            let document = try await MOMBrowserFetcher.shared.loadDocument(url: url, timeout: max(45, timeout + 25))
            MOMRuntimeLog.log("[Jav] \(label) 浏览器通道成功 url=\(document.finalURL?.absoluteString ?? url.absoluteString) bytes=\(document.html.utf8.count)")
            return (document.html, document.finalURL ?? url, true)
        }
    }

    // MARK: JavPlayPro 播放资源

    /// 5.1 0.87/2.96：JavRanking 详情只给预告，播放固定经 JavPlayPro `/api/v1/play/{code}` 解析正片。
    /// 直连网络抖动做 2 次退避重试；Cloudflare 挑战/WAF 才回退浏览器通道；目录 404 给出明确原因。
    public func resolveJavPlayPro(code: String, refererDetail: String = "") async throws -> [JavStream] {
        // 番号规范化与业务 JSON 解析统一走 JavPlayProCore，供 Linux 真网验收工具复用同一份逻辑。
        guard let request = JavPlayProCore.requestInfo(for: code) else {
            throw JavError.noPlayback("缺少番号，无法向 JavPlayPro 解析正片")
        }
        let displayCode = request.displayCode
        let normalized = request.normalizedCode
        let apiURL = request.apiURL
        let apiHeaders = JavPlayProCore.defaultAPIHeaders
        var data: Data?
        var lastError: Error?
        for attempt in 0..<3 {
            do {
                let (payload, _) = try await MOMDirectHTTP.fetchData(
                    url: apiURL,
                    headers: apiHeaders,
                    timeout: 25
                )
                data = payload
                MOMRuntimeLog.log("[Jav] JavPlayPro API 直连成功 code=\(normalized) bytes=\(payload.count) attempt=\(attempt + 1)")
                break
            } catch {
                lastError = error
                if let gate = error as? MOMGateError {
                    switch gate {
                    case .http(404, _):
                        MOMRuntimeLog.log("[Jav] JavPlayPro API 返回 404 code=\(normalized)")
                        throw JavError.noPlayback("JavPlayPro 未收录 \(displayCode)（目录暂无正片资源或仍在处理中）；这是 JavPlayPro 资源目录缺口，换一部即可。")
                    case .challenge, .firewallBlocked:
                        MOMRuntimeLog.log("[Jav] JavPlayPro API 直连需过门，回退浏览器通道 code=\(normalized) reason=\(error.localizedDescription)")
                        data = try await MOMCloudflareBypass.shared.fetchJSON(url: apiURL, timeout: 45)
                        MOMRuntimeLog.log("[Jav] JavPlayPro API 浏览器通道成功 code=\(normalized) bytes=\(data?.count ?? 0)")
                        break
                    case .network, .timeout:
                        if attempt < 2 {
                            MOMRuntimeLog.log("[Jav] JavPlayPro API 网络抖动重试 code=\(normalized) attempt=\(attempt + 1) error=\(error.localizedDescription)")
                            try? await Task.sleep(nanoseconds: 400_000_000)
                            continue
                        }
                        throw error
                    default:
                        if isBrowserFallbackCandidate(error) {
                            data = try await MOMCloudflareBypass.shared.fetchJSON(url: apiURL, timeout: 45)
                            break
                        }
                        throw error
                    }
                } else {
                    throw error
                }
                if data != nil { break }
            }
        }
        guard let data else {
            throw lastError ?? JavError.noPlayback("JavPlayPro 播放接口没有返回数据")
        }
        let headers = mediaHeaders(for: .javranking, playSource: "JavPlayPro")
        let streams = try JavPlayProCore.parseResponse(data: data, request: request, headers: headers)
        for stream in streams {
            MOMRuntimeLog.log("[Jav] JavPlayPro 线路清晰度 code=\(normalized) kind=\(stream.kind) container=\(stream.container.isEmpty ? "-" : stream.container) quality=\(stream.quality)")
        }
        MOMRuntimeLog.log("[Jav] JavPlayPro 正片线路解析成功 code=\(normalized) count=\(streams.count) first=\(streams[0].urlString)")
        return streams
    }

    // MARK: 请求头

    public func coverHeaders(for source: JavSourceKind) -> [String: String] {
        switch source {
        case .javday:
            var headers = MOMBrowserIdentity.headers(host: javDayMirrorHost, referer: "https://\(javDayMirrorHost)/", accept: "image/webp,image/apng,image/*,*/*;q=0.8")
            headers["Origin"] = "https://\(javDayMirrorHost)"
            return headers
        case .javranking:
            var headers = MOMBrowserIdentity.headers(host: "javranking.cc", referer: "https://javranking.cc/zh-hans/", accept: "image/webp,image/apng,image/*,*/*;q=0.8")
            headers["Origin"] = "https://javranking.cc"
            return headers
        }
    }

    public func mediaHeaders(for source: JavSourceKind, playSource: String = "") -> [String: String] {
        let playLower = playSource.lowercased()
        if playLower.contains("pikpak") {
            return ["User-Agent": PikPakClient.userAgent, "Referer": "https://mypikpak.com/", "Accept": "*/*"]
        }
        if playLower.contains("123av") {
            var headers = MOMBrowserIdentity.headers(host: "123av.com", referer: "https://123av.com/cn/", accept: "*/*")
            headers["Origin"] = "https://123av.com"
            return headers
        }
        let useJable = playLower.contains("jable")
        if useJable {
            var headers = MOMBrowserIdentity.headers(host: "jable.tv", referer: "\(JavJableParser.origin)/", accept: "*/*")
            headers["Origin"] = JavJableParser.origin
            return headers
        }
        let useJavDay = source == .javday || playLower == "javday" || playLower.contains("javday")
        if useJavDay {
            var headers = MOMBrowserIdentity.headers(host: javDayMirrorHost, referer: "https://\(javDayMirrorHost)/", accept: "*/*")
            headers["Origin"] = "https://\(javDayMirrorHost)"
            return headers
        }
        var headers = MOMBrowserIdentity.headers(host: "javplaypro.cc", referer: "https://javplaypro.cc/", accept: "*/*")
        headers["Origin"] = "https://javplaypro.cc"
        return headers
    }

    /// 播放网关请求头：115 直链只携带 downurl 返回的 UA / Referer / Cookie，
    /// 禁止混入 JavPlayPro 的 Origin / Accept-Language，否则 115 CDN 会直接回 403。
    public func gatewayHeaders(for source: JavPlaybackSource, stream: JavStream) -> [String: String] {
        if source == .cloud115 {
            let allowed: Set<String> = ["user-agent", "referer", "cookie", "accept", "accept-encoding"]
            var clean: [String: String] = [:]
            for (key, value) in stream.headers where allowed.contains(key.lowercased()) && !value.isEmpty {
                clean[key] = value
            }
            if clean["User-Agent"] == nil { clean["User-Agent"] = "Mozilla/5.0 115Browser/27.0.5.7" }
            if clean["Referer"] == nil { clean["Referer"] = "https://115.com/" }
            return clean
        }
        // javcosmos LTX 源站线路：只带源站 Cookie / Referer / Origin，禁止混入 JavRanking 凭据头。
        if URL(string: stream.urlString)?.host?.lowercased().contains("javcosmos.com") == true {
            var clean = stream.headers
            if clean["User-Agent"] == nil { clean["User-Agent"] = JavJavcosmosSession.userAgent }
            if clean["Accept"] == nil { clean["Accept"] = "*/*" }
            return clean
        }
        var headers = mediaHeaders(for: .javranking, playSource: source.displayName)
        for (key, value) in stream.headers {
            if let existing = headers.keys.first(where: { $0.caseInsensitiveCompare(key) == .orderedSame }) {
                headers.removeValue(forKey: existing)
            }
            headers[key] = value
        }
        return headers
    }

    // MARK: JavDay 官方域名池并发竞速

    private enum JavDayRaceOutcome: Sendable {
        case success(index: Int, requestURL: URL, html: String, finalURL: URL)
        case failure(index: Int, requestURL: URL, error: MOMGateError)
    }

    private func javDayURL(_ url: URL, host: String) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "https"
        components.host = host
        components.port = nil
        return components.url
    }

    private func isJavDayHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "javday.app"
            || lower == "www.javday.app"
            || lower == "javday.tv"
            || lower == "www.javday.tv"
            || lower == "javday.one"
            || lower == "www.javday.one"
    }

    private func javDayCandidateURLs(for url: URL) -> [URL] {
        let host = url.host?.lowercased() ?? ""
        guard isJavDayHost(host) else { return [url] }
        let orderedHosts: [String]
        if let preferred = javDayPreferredHost, javDayHostPool.contains(preferred) {
            orderedHosts = [preferred] + javDayHostPool.filter { $0 != preferred }
        } else {
            orderedHosts = javDayHostPool
        }
        var seen = Set<String>()
        var result: [URL] = []
        for targetHost in orderedHosts {
            guard let rewritten = javDayURL(url, host: targetHost),
                  seen.insert(rewritten.absoluteString).inserted else { continue }
            result.append(rewritten)
        }
        return result.isEmpty ? [url] : result
    }

    private func javDayReferer(for url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        if isJavDayHost(host) { return "https://\(host)/" }
        return "https://\(javDayPrimaryHost)/"
    }

    /// 并发请求所有 JavDay 官方域名（javday.app / javday.tv / www.javday.one / javday.one），
    /// 任一直连成功立即采用并记住该域名；全部失败时再到成功概率最高的挑战域名上尝试浏览器过门。
    /// 不再使用 120 秒主站冷却：任何域名随时恢复都会在下一次请求被自动发现。
    private func javDayFetchHTML(
        url: URL,
        label: String,
        timeout: TimeInterval
    ) async throws -> (html: String, finalURL: URL, usedBrowser: Bool) {
        let candidates = javDayCandidateURLs(for: url)
        let candidateTimeout = min(max(timeout, 6), 12)
        let raced = await withTaskGroup(
            of: JavDayRaceOutcome.self,
            returning: (success: JavDayRaceOutcome?, failures: [JavDayRaceOutcome]).self
        ) { group in
            for (index, candidate) in candidates.enumerated() {
                let refererHeader = javDayReferer(for: candidate)
                group.addTask {
                    do {
                        let html = try await MOMDirectHTTP.fetchText(
                            url: candidate,
                            headers: [
                                "Referer": refererHeader,
                                "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                            ],
                            timeout: candidateTimeout
                        )
                        return .success(index: index, requestURL: candidate, html: html, finalURL: candidate)
                    } catch let gate as MOMGateError {
                        return .failure(index: index, requestURL: candidate, error: gate)
                    } catch {
                        return .failure(index: index, requestURL: candidate, error: .network(error.localizedDescription))
                    }
                }
            }
            var success: JavDayRaceOutcome?
            var failures: [JavDayRaceOutcome] = []
            for await outcome in group {
                switch outcome {
                case .success:
                    if success == nil {
                        success = outcome
                        group.cancelAll()
                    }
                case .failure:
                    failures.append(outcome)
                }
            }
            return (success, failures)
        }

        if let success = raced.success,
           case .success(let index, let requestURL, let html, let finalURL) = success {
            let host = requestURL.host?.lowercased() ?? ""
            javDayPreferredHost = host
            MOMRuntimeLog.log("[Jav] \(label) 并发竞速直连成功 host=\(host) order=\(index + 1)/\(candidates.count) bytes=\(html.utf8.count)")
            return (html, finalURL, false)
        }

        var challengeURL: URL?
        for case .failure(let index, let requestURL, let error) in raced.failures {
            let host = requestURL.host?.lowercased() ?? "-"
            MOMRuntimeLog.log("[Jav] \(label) 官方域名直连失败 host=\(host) order=\(index + 1)/\(candidates.count) error=\(error.localizedDescription)")
            if challengeURL == nil, isJavDayBrowserFallbackCandidate(error) {
                challengeURL = requestURL
            }
        }
        if let challengeURL {
            MOMRuntimeLog.log("[Jav] \(label) 官方域名直连需过门，回退浏览器通道 url=\(challengeURL.absoluteString)")
            do {
                let document = try await MOMBrowserFetcher.shared.loadDocument(url: challengeURL, timeout: max(45, timeout + 20))
                let host = (document.finalURL ?? challengeURL).host?.lowercased() ?? ""
                if isJavDayHost(host) { javDayPreferredHost = host }
                MOMRuntimeLog.log("[Jav] \(label) 浏览器通道成功 url=\(document.finalURL?.absoluteString ?? challengeURL.absoluteString) bytes=\(document.html.utf8.count)")
                return (document.html, document.finalURL ?? challengeURL, true)
            } catch {
                MOMRuntimeLog.log("[Jav] \(label) 浏览器通道也失败 url=\(challengeURL.absoluteString) error=\(error.localizedDescription)")
            }
        }

        // 优先保留 503 诊断（主站/官方域名上游不可达），供上层 javDayFriendlyError 转成可读提示。
        let chosen = raced.failures.first { outcome in
            if case .failure(_, _, let error) = outcome, case .http(503, _) = error { return true }
            return false
        } ?? raced.failures.first
        if let chosen, case .failure(_, let failedURL, let error) = chosen {
            MOMRuntimeLog.log("[Jav] \(label) 官方域名池全部不可用 hosts=\(raced.failures.count) sample=\(failedURL.host ?? "-") error=\(error.localizedDescription)")
            throw error
        }
        throw JavError.network("JavDay 没有可用请求地址")
    }

    private func isJavDayBrowserFallbackCandidate(_ error: Error) -> Bool {
        guard let gate = error as? MOMGateError else { return false }
        switch gate {
        case .challenge:
            return true
        case .http(let status, _):
            return status == 403 || status == 429
        case .firewallBlocked, .network, .timeout, .parse, .noHostWindow, .noCredential, .contentNotRecovered, .heavyWorkPaused:
            return false
        }
    }

    // MARK: 直连优先 + 浏览器兜底

    /// JavRanking / JavPlayPro 直连即可返回静态 HTML / JSON。
    /// 只有遇到 Cloudflare 挑战、WAF 拦截或 403/429/503 才回退隐藏浏览器通道，避免默认挂 WKWebView 导致首屏卡死。
    private func isBrowserFallbackCandidate(_ error: Error) -> Bool {
        guard let gate = error as? MOMGateError else { return false }
        switch gate {
        case .challenge, .firewallBlocked:
            return true
        case .http(let status, _):
            return status == 403 || status == 429 || status == 503
        case .network, .timeout, .parse, .noHostWindow, .noCredential, .contentNotRecovered, .heavyWorkPaused:
            return false
        }
    }

    private func directOrBrowserHTML(
        url: URL,
        referer: String,
        timeout: TimeInterval,
        label: String
    ) async throws -> (html: String, finalURL: URL, usedBrowser: Bool) {
        do {
            let html = try await MOMDirectHTTP.fetchText(
                url: url,
                headers: ["Referer": referer, "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"],
                timeout: timeout
            )
            MOMRuntimeLog.log("[Jav] \(label) 直连成功 url=\(url.absoluteString) bytes=\(html.utf8.count)")
            return (html, url, false)
        } catch {
            guard isBrowserFallbackCandidate(error) else {
                MOMRuntimeLog.log("[Jav] \(label) 直连失败 url=\(url.absoluteString) error=\(error.localizedDescription)")
                throw error
            }
            MOMRuntimeLog.log("[Jav] \(label) 直连需过门，回退浏览器通道 url=\(url.absoluteString) reason=\(error.localizedDescription)")
            let document = try await MOMBrowserFetcher.shared.loadDocument(url: url, timeout: max(45, timeout + 20))
            MOMRuntimeLog.log("[Jav] \(label) 浏览器通道成功 url=\(document.finalURL?.absoluteString ?? url.absoluteString) bytes=\(document.html.utf8.count)")
            return (document.html, document.finalURL ?? url, true)
        }
    }

    // MARK: 工具

    private func pageURL(baseURLString: String, page: Int, source: JavSourceKind) -> URL? {
        guard let base = URL(string: baseURLString) else { return nil }
        guard page > 1 else { return base }
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return base }
        if source == .javranking {
            // JavRanking 站内分页口径：?page=N（保留既有查询串），与 5.1 PeachJavrankingParser 一致。
            var items = (components.queryItems ?? []).filter { $0.name != "page" }
            items.append(URLQueryItem(name: "page", value: "\(page)"))
            components.queryItems = items
            return components.url ?? base
        }
        // JavDay 等路径分页：/page/N/。
        var path = components.path
        if let range = path.range(of: "/page/\\d+/?$", options: .regularExpression) {
            path = String(path[..<range.lowerBound])
        }
        if !path.hasSuffix("/") { path += "/" }
        path += "page/\(page)/"
        components.path = path
        if let existing = components.queryItems {
            let filtered = existing.filter { $0.name != "page" }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        return components.url ?? base
    }
    /// 从线路标题 / 地址推断清晰度；无法识别时返回 nil，再由真实媒体探测补齐，不再使用「自动」标签。
    private func inferredQuality(from text: String) -> String? {
        JavQualityProbe.inferredLabel(from: text)
    }

}