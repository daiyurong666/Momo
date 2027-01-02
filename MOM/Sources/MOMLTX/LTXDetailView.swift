import SwiftUI
import UIKit
import MOMCloud
import MOMDesign
import MOMPlayer
import MOMPikPak
import MOMPeach

// MARK: - 详情页

/// LTX 资源详情：封面高斯模糊作为背景；解析 API `resources` 返回的全部磁力 / ed2k 链接；
/// 未过门时由用户点击「过门」在完整浏览器里手动完成，不隐藏浏览器、不自动点击。
/// 布局顺序：封面 → 两行可展开标题 → 115 云播 / PikPak 原生液态玻璃按钮 → 标签 / 演员 / 时间 → 资源链接。
public struct LTXDetailView: View {
    @State private var item: LTXItem
    @State private var isRefreshingLink = false
    @State private var linkError: String?
    @State private var showLoginPrompt = false
    @State private var showManualGate = false
    @State private var copiedResourceID: String?
    @State private var playRequest: LTXPlayRequest?
    @State private var didAttemptLinkRefresh = false
    @State private var isCloud115Running = false
    @State private var cloud115Stage = ""
    @State private var cloud115Percent: Double = 0
    @State private var cloud115StartedAt: Date?
    @State private var cloud115Error: String?
    @State private var show115LoginPrompt = false
    @State private var cloud115Task: Task<Void, Never>?

    @StateObject private var pikPakStore = PikPakAccountStore.shared
    @StateObject private var cloud115Store = Peach115AccountStore.shared
    @StateObject private var gateSession = LTXGateSession.shared

    private let parentZoomNamespace: Namespace.ID?

    public init(item: LTXItem, parentZoomNamespace: Namespace.ID? = nil) {
        self._item = State(initialValue: item)
        self.parentZoomNamespace = parentZoomNamespace
    }

    private var cloudEnabled: Bool { MOMCloudConfig.isEnabled }

    /// 云模式不要求本机过门；本机模式仍以真实过门凭证为准。
    private var hasPass: Bool { cloudEnabled || gateSession.isVerified }

    private var visibleActors: [String] {
        item.actors
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var resources: [LTXResource] { item.allResources }

    public var body: some View {
        ZStack {
            LTXCoverBackdrop(urlString: item.coverURLString)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    coverSection
                    titleSection
                    playbackSection
                    metadataSection
                    linkSection
                }
                .padding(.top, Space.sm)
                .padding(.bottom, Space.xxxl)
            }
        }
        .navigationTitle(item.code)
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .task {
            if !cloudEnabled { gateSession.refreshVerificationState() }
            await refreshLinkIfNeeded()
        }
        .onAppear {
            if !cloudEnabled { gateSession.refreshVerificationState() }
        }
        .alert("尚未登录 PikPak 网盘", isPresented: $showLoginPrompt) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("请先前往「文件源 → 登录 PikPak 网盘」完成登录，再返回此处点击 PikPak 秒播。")
        }
        .alert("尚未登录 115 网盘", isPresented: $show115LoginPrompt) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("请先前往「设置 → 网盘登录凭证」登录 115 网盘，再返回 LTX 详情页点击 115 云播。")
        }
        .sheet(isPresented: $showManualGate) {
            LTXManualGateView {
                gateSession.refreshVerificationState()
                showManualGate = false
                if !cloudEnabled {
                    Task { await refreshLink(force: true) }
                }
            }
        }
        .fullScreenCover(item: $playRequest) { request in
            LTXPlayerView(request: request)
        }
        .onDisappear {
            guard playRequest == nil else { return }
            cloud115Task?.cancel()
            cloud115Task = nil
        }
    }

    // MARK: 封面（屏幕宽度 × 原图比例）

    private var coverSection: some View {
        LTXCoverImage(urlString: item.coverURLString, fallbackAspectRatio: 3.0 / 4.0, privacyBlurEnabled: true)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.hero, style: .continuous)
                    .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
            }
            .shadow(color: Color.black.opacity(0.18), radius: 18, x: 0, y: 8)
            .padding(.horizontal, Space.sm)
            .accessibilityLabel("\(item.code) 封面")
    }

    // MARK: 标题（两行折叠 + 展开按钮）

    private var titleSection: some View {
        LTXExpandableTitle(text: item.displayTitle)
            .padding(.horizontal, Space.margin)
    }

    // MARK: 播放按钮（115 云播 / PikPak 秒播：iOS 原生液态玻璃）

    private var playbackSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            cloud115PlayButton
            if cloud115Store.activeCookie.isEmpty {
                loginNotice("未登录115网盘，请先登录")
            }
            if let cloud115Error, !cloud115Error.isEmpty {
                Text(cloud115Error)
                    .font(.footnote)
                    .foregroundStyle(StateColor.error)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            pikPakPlayButton
            if !pikPakStore.isLoggedIn {
                loginNotice("未登录PIKPAK网盘，请先登录")
            }
        }
        .padding(.horizontal, Space.margin)
    }

    /// 登录状态提示固定放在对应播放按钮下方，按钮内部只保留功能标题与图标。
    private func loginNotice(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(StateColor.warning)
                .padding(.top, 2)
            Text(text)
                .font(.footnote)
                .foregroundStyle(TextColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var cloud115Links: [String] {
        item.allResources
            .filter(\.isPlayable)
            .map { $0.link.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var cloud115Subtitle: String {
        if isCloud115Running {
            return cloud115Stage.isEmpty ? "正在解析 115 云播…" : cloud115Stage
        }
        if cloud115Store.activeCookie.isEmpty {
            return ""
        }
        if cloud115Links.isEmpty {
            return hasPass ? "当前资源未解析到磁力 / ed2k 链接" : "尚未完成过门 · 仍可先尝试离线链接"
        }
        return "自动提交磁力 / ed2k 到 115 云下载并起播"
    }

    /// 独立 115 云播入口：提交/接管磁力或 ed2k → 实时阶段与毫秒计时 → 115 直链经回环网关注入请求头起播。
    private var cloud115PlayButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            cloud115Task = Task { await startCloud115Playback() }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    Group {
                        if isCloud115Running {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Brand.onAccentControl)
                        } else {
                            Image(systemName: "icloud.and.arrow.down.fill")
                                .font(.title3.weight(.semibold))
                        }
                    }
                    .frame(width: 28, height: 28)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("115 云播")
                            .font(.headline.weight(.semibold))
                            .lineLimit(1)
                        if !cloud115Subtitle.isEmpty {
                            Text(cloud115Subtitle)
                                .font(.caption)
                                .opacity(0.78)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if !isCloud115Running {
                        Image(systemName: "play.circle.fill")
                            .font(.title2.weight(.semibold))
                            .opacity(0.96)
                    }
                }
                if isCloud115Running {
                    VStack(alignment: .leading, spacing: 6) {
                        TimelineView(.periodic(from: .now, by: 0.05)) { context in
                            let started = cloud115StartedAt
                            let elapsedMs = started.map { max(0, Int(context.date.timeIntervalSince($0) * 1000)) } ?? 0
                            Text("\(String(format: "%.0f", cloud115Percent))% · \(elapsedMs) ms")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .opacity(0.85)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ProgressView(value: min(max(cloud115Percent, 0), 100), total: 100)
                            .progressViewStyle(.linear)
                            .tint(Brand.onAccentControl)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(NativeLiquidGlassButtonStyle(.prominent))
        .disabled(isRefreshingLink)
        .accessibilityLabel("115 云播")
        .accessibilityValue(isCloud115Running ? "\(cloud115Stage) \(Int(cloud115Percent))%" : cloud115Subtitle)
    }

    private var pikPakPlayButton: some View {
        Button {
            tapPlay()
        } label: {
            HStack(spacing: Space.xs) {
                if isRefreshingLink {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "play.fill")
                        .font(.body.weight(.semibold))
                }
                Text(isRefreshingLink ? "正在刷新链接…" : "PikPak 秒播")
                    .font(.headline.weight(.semibold))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: Space.xs)
                Image(systemName: "play.circle.fill")
                    .font(.title3.weight(.semibold))
                    .opacity(pikPakStore.isLoggedIn ? 1 : 0.55)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(NativeLiquidGlassButtonStyle(.regular))
        .disabled(isRefreshingLink)
        .accessibilityHint("使用 PikPak 网盘解析磁力或 ed2k 并播放，需先在文件源登录")
    }

    // MARK: 标签 / 演员 / 时间

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: 6) {
                LTXBadge(text: item.code, foreground: .primary, background: Color.primary.opacity(0.10))
                if item.hasPlayableLink {
                    LTXBadge(
                        text: item.linkTypeLabel,
                        foreground: .primary,
                        background: Color.primary.opacity(0.14)
                    )
                } else if !hasPass {
                    LTXBadge(text: "未过门", foreground: .secondary, background: Color.primary.opacity(0.07))
                }
                if !item.scoreText.isEmpty {
                    LTXBadge(text: "评分 \(item.scoreText)", foreground: .primary, background: Color.primary.opacity(0.10))
                }
                if !item.displaySize.isEmpty {
                    LTXBadge(text: item.displaySize, foreground: .secondary, background: Color.primary.opacity(0.08))
                }
                Spacer(minLength: 0)
            }

            if !visibleActors.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "person.fill")
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .padding(.top, 2)
                    Text(visibleActors.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !item.date.isEmpty || !item.maker.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "calendar")
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                        .padding(.top, 2)
                    Text([item.date, item.maker].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !item.genres.isEmpty {
                Text(item.genres.prefix(6).joined(separator: " / "))
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                    .lineLimit(2)
            }

            if !item.originalTitle.isEmpty, item.originalTitle != item.displayTitle {
                Text(item.originalTitle)
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Space.margin)
    }

    // MARK: 链接状态

    private var linkSection: some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(spacing: 6) {
                    Image(systemName: resources.isEmpty ? "internaldrive" : "link.circle.fill")
                        .font(.body)
                        .foregroundStyle(resources.isEmpty ? .secondary : .primary)
                    Text(resources.isEmpty ? "资源链接" : "已获取 \(resources.count) 条\(resources.isEmpty ? "" : "磁力 / ed2k")")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    if isRefreshingLink {
                        ProgressView().controlSize(.small)
                    }
                }

                if !resources.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(resources.enumerated()), id: \.element.id) { index, resource in
                            resourceRow(resource)
                            if index < resources.count - 1 {
                                Divider().opacity(0.35)
                            }
                        }
                    }
                } else if isRefreshingLink {
                    Text(cloudEnabled ? "正在向 MOM-Cloud 刷新资源链接…" : "正在通过已有凭证补全资源链接…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if cloudEnabled {
                    Text("MOM-Cloud 当前未返回该资源的磁力 / ed2k，可点击「刷新链接」由云端重试；云端暂未完成 LTX 过门时只提供目录、封面与元数据。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !hasPass {
                    Text("LTX 详情页的磁力 / ed2k 由加密接口返回，需要先由你手动完成过门。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("当前尚未返回磁力 / ed2k，可点击下方「刷新链接」重试。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let linkError, !linkError.isEmpty {
                    Text(linkError)
                        .font(.footnote)
                        .foregroundStyle(StateColor.error)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: Space.sm) {
                    Button {
                        if cloudEnabled {
                            Task { await refreshLink(force: true) }
                        } else if !hasPass {
                            showManualGate = true
                        } else {
                            Task { await refreshLink(force: true) }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: hasPass ? "arrow.clockwise" : "shield")
                                .font(.footnote.weight(.semibold))
                            Text(hasPass ? "刷新链接" : "手动过门")
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(LTXSecondaryButtonStyle())
                    .disabled(isRefreshingLink)

                    if hasPass && !cloudEnabled {
                        Button {
                            showManualGate = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "shield")
                                    .font(.footnote.weight(.semibold))
                                Text("重新过门")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(minWidth: 104)
                        }
                        .buttonStyle(LTXSecondaryButtonStyle())
                        .disabled(isRefreshingLink)
                    }
                }
            }
        }
        .padding(.horizontal, Space.margin)
    }

    private func resourceRow(_ resource: LTXResource) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                LTXBadge(text: resource.typeLabel, foreground: .primary, background: Color.primary.opacity(0.10))
                if !resource.displaySize.isEmpty {
                    LTXBadge(text: resource.displaySize, foreground: .secondary, background: Color.primary.opacity(0.06))
                }
                if resource.pending {
                    LTXBadge(text: "待确认", foreground: .secondary, background: Color.primary.opacity(0.06))
                }
                Spacer(minLength: 0)
                Button {
                    UIPasteboard.general.string = resource.link
                    copiedResourceID = resource.id
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copiedResourceID == resource.id ? "checkmark" : "doc.on.doc")
                        Text(copiedResourceID == resource.id ? "已复制" : "复制")
                    }
                    .font(.caption.weight(.semibold))
                    .frame(minHeight: 32)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("复制\(resource.typeLabel)链接")
            }
            Text(resource.link)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(.vertical, 8)
    }

    // MARK: 115 云播执行

    private func startCloud115Playback() async {
        guard !isCloud115Running else { return }
        if cloud115Store.activeCookie.isEmpty {
            show115LoginPrompt = true
            return
        }
        let links = cloud115Links
        guard !links.isEmpty else {
            if !hasPass {
                linkError = "请先点击「手动过门」完成验证，再刷新磁力资源。"
                showManualGate = true
            } else {
                cloud115Error = "当前资源未解析到磁力或 ed2k 链接，无法使用 115 云播。"
            }
            return
        }
        isCloud115Running = true
        cloud115Error = nil
        cloud115StartedAt = Date()
        cloud115Stage = "正在准备 115 云播…"
        cloud115Percent = 0
        defer {
            isCloud115Running = false
            cloud115Task = nil
        }
        do {
            let started = Date()
            let resolved = try await Peach115CloudPlayback.shared.resolve(
                links: links,
                displayName: item.displayTitle,
                progress: { text, percent in
                    DispatchQueue.main.async {
                        cloud115Stage = text
                        cloud115Percent = max(0, min(100, percent))
                    }
                }
            )
            let sources = await makeCloud115Sources(resolved)
            guard !sources.isEmpty else {
                throw PeachError.message("115 云播未返回可用的播放地址")
            }
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            MOMRuntimeLog.log("[LTX] 115 云播解析成功 code=\(item.code) sources=\(sources.count) elapsed=\(elapsed)ms")
            cloud115Stage = "115 云播解析完成，正在起播…"
            cloud115Percent = 100
            let plan = MOMPlayerPlan(
                episode: 1,
                totalEpisodes: 1,
                title: item.code,
                subtitle: "LTX 专区 · 115 云播 · 115 网盘回环",
                sources: sources
            )
            playRequest = LTXPlayRequest(item: item, mode: .cloud115, preloadedPlan: plan)
        } catch is CancellationError {
            return
        } catch let error as PeachError {
            if error.isCancellation { return }
            cloud115Error = "115 云播失败：\(error.localizedDescription)"
            MOMRuntimeLog.log("[LTX] 115 云播失败 code=\(item.code) error=\(error.localizedDescription)")
        } catch {
            cloud115Error = "115 云播失败：\(error.localizedDescription)"
            MOMRuntimeLog.log("[LTX] 115 云播失败 code=\(item.code) error=\(error.localizedDescription)")
        }
    }

    private func makeCloud115Sources(_ resolved: [Peach115PlaybackSource]) async -> [MOMPlayerSource] {
        var sources: [MOMPlayerSource] = []
        for (index, source) in resolved.enumerated() {
            guard let remote = URL(string: source.urlString) else { continue }
            let pathExt = remote.pathExtension.lowercased()
            let quality = source.qualityLabel.isEmpty ? "自动" : source.qualityLabel
            let label = "115 云播 · \(quality) · 115 网盘回环"
            let fastStart = pathExt == "mp4" || pathExt == "mov"
            // 租约探测/监听启动在独立队列执行，主线程只等待结果，不再被 Semaphore/Thread.sleep 卡住。
            if let lease = await PeachPlaybackGateway.shared.leaseAsync(for: remote, headers: source.headers) {
                sources.append(MOMPlayerSource(
                    id: "ltx-115-\(index)-\(source.urlString.hashValue)",
                    url: lease.url,
                    subtitleCode: item.code,
                    subtitleTitle: item.displayTitle,
                    label: label,
                    fastStart: fastStart
                ))
            } else {
                sources.append(MOMPlayerSource(
                    id: "ltx-115-\(index)-\(source.urlString.hashValue)",
                    url: remote,
                    headers: source.headers,
                    subtitleCode: item.code,
                    subtitleTitle: item.displayTitle,
                    label: label,
                    fastStart: fastStart
                ))
            }
        }
        return sources
    }

    private func tapPlay() {
        guard pikPakStore.isLoggedIn else {
            showLoginPrompt = true
            return
        }
        guard item.hasPlayableLink else {
            if !hasPass {
                linkError = "请先点击「手动过门」完成验证，再刷新资源链接。"
                showManualGate = true
            } else {
                linkError = "当前尚未解析到磁力 / ed2k 直链，请点击「刷新链接」重试。"
            }
            return
        }
        playRequest = LTXPlayRequest(item: item, mode: .pikPak, preloadedPlan: nil)
    }

    private func refreshLinkIfNeeded() async {
        guard !didAttemptLinkRefresh else { return }
        didAttemptLinkRefresh = true
        // 云模式进入详情且目录缓存里还没有链接时，向 MOM-Cloud 详情接口按需领取磁力 / ed2k。
        if cloudEnabled {
            guard !item.hasPlayableLink else { return }
            await refreshCloudLink(force: false)
            return
        }
        guard !item.hasPlayableLink else { return }
        guard hasPass else { return }
        await refreshLink(force: false)
    }

    private func refreshLink(force: Bool) async {
        guard !isRefreshingLink else { return }
        if cloudEnabled {
            await refreshCloudLink(force: true)
            return
        }
        if !force, item.hasPlayableLink { return }
        if LTXService.shared.hasStoredPass {
            gateSession.refreshVerificationState()
        }
        guard hasPass else {
            linkError = "请先点击「手动过门」完成人工验证。"
            return
        }
        isRefreshingLink = true
        linkError = nil
        defer { isRefreshingLink = false }
        do {
            if let fetched = try await LTXService.shared.item(code: item.code) {
                var merged = fetched
                if merged.cover.isEmpty { merged.cover = item.cover }
                if merged.title.isEmpty { merged.title = item.title }
                if merged.titleZh.isEmpty { merged.titleZh = item.titleZh }
                if merged.shot.isEmpty { merged.shot = item.shot }
                if merged.allResources.isEmpty, item.hasPlayableLink {
                    merged.mergeResources(item.allResources)
                }
                item = merged
                if merged.hasPlayableLink {
                    MOMRuntimeLog.log("[LTX] 详情链接已刷新 code=\(merged.code) resources=\(merged.allResources.count)")
                } else {
                    linkError = LTXError.noLink.localizedDescription
                }
            } else {
                linkError = "LTX 接口未返回番号 \(item.code) 的详情"
            }
        } catch {
            linkError = error.localizedDescription
            MOMRuntimeLog.log("[LTX] 详情链接刷新失败 code=\(item.code) error=\(error.localizedDescription)")
        }
    }

    /// 云模式刷新：仅请求 MOM-Cloud 的 LTX 详情接口；云端返回 403/配额耗尽/缺链接时保留已有元数据并给出明确提示，不弹本机过门。
    /// 进入详情时先走 fast 秒开路径；若云端尚无链接，后台领取期间自动轮询，拿到后立即刷新页面。
    private func refreshCloudLink(force: Bool = true) async {
        guard !isRefreshingLink else { return }
        isRefreshingLink = true
        linkError = nil
        defer { isRefreshingLink = false }
        do {
            var result = try await LTXCloudService.shared.item(code: item.code, refresh: force)
            applyCloudResult(result)
            if item.hasPlayableLink {
                logCloudReady(result, force: force)
                return
            }
            if !force && result.linkPending {
                for _ in 0..<30 {
                    if Task.isCancelled { return }
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if Task.isCancelled { return }
                    let polled = try await LTXCloudService.shared.item(code: item.code, refresh: false)
                    result = polled
                    applyCloudResult(polled)
                    if item.hasPlayableLink {
                        logCloudReady(polled, force: false)
                        return
                    }
                    if let claimError = polled.linkClaimError, !claimError.isEmpty, !polled.linkPending {
                        setCloudLinkError(claimError)
                        return
                    }
                    if !polled.linkPending, let refreshError = polled.refreshError, !refreshError.isEmpty {
                        setCloudLinkError(refreshError)
                        return
                    }
                }
                linkError = "MOM-Cloud 正在后台获取链接，请稍后点击「刷新链接」重试。"
                MOMRuntimeLog.log("[LTX][Cloud] 详情链接轮询超时 code=\(item.code)")
                return
            }
            if let claimError = result.linkClaimError, !claimError.isEmpty {
                setCloudLinkError(claimError)
            } else if let refreshError = result.refreshError, !refreshError.isEmpty {
                setCloudLinkError(refreshError)
            } else {
                linkError = LTXError.noLink.localizedDescription
            }
        } catch {
            linkError = error.localizedDescription
            MOMRuntimeLog.log("[LTX][Cloud] 详情链接刷新失败 code=\(item.code) error=\(error.localizedDescription)")
        }
    }

    private func applyCloudResult(_ result: LTXCloudItemResult) {
        var merged = result.item
        if merged.cover.isEmpty { merged.cover = item.cover }
        if merged.title.isEmpty { merged.title = item.title }
        if merged.titleZh.isEmpty { merged.titleZh = item.titleZh }
        if merged.shot.isEmpty { merged.shot = item.shot }
        if merged.allResources.isEmpty, item.hasPlayableLink {
            merged.mergeResources(item.allResources)
        }
        item = merged
    }

    private func logCloudReady(_ result: LTXCloudItemResult, force: Bool) {
        if let refreshError = result.refreshError, !refreshError.isEmpty {
            MOMRuntimeLog.log("[LTX][Cloud] 详情已有缓存链接，远端刷新失败 code=\(item.code) error=\(refreshError)")
        }
        if let claimError = result.linkClaimError, !claimError.isEmpty {
            MOMRuntimeLog.log("[LTX][Cloud] 详情链接部分领取 code=\(item.code) error=\(claimError)")
        }
        MOMRuntimeLog.log("[LTX][Cloud] 详情链接已就绪 code=\(item.code) resources=\(item.allResources.count) force=\(force)")
    }

    private func setCloudLinkError(_ raw: String) {
        let reason: String
        if raw == "LTX_DAILY_QUOTA_EXCEEDED" {
            reason = "云端今日链接领取配额已用完，次日自动恢复"
        } else if raw == "LTX_BROWSER_RATE_LIMITED" || raw == "LTX_RATE_LIMITED" {
            reason = "云端领取任务较忙，请约 20 秒后点击「刷新链接」重试"
        } else if raw == "LTX_BROWSER_DAILY_LIMIT" {
            reason = "云端浏览器今日额度已用完，次日自动恢复"
        } else if raw == "LTX_GATE_EXPIRED" || raw == "LTX_GATE_NOT_CONFIGURED" {
            reason = "云端暂未通过 LTX 过门（\(raw)）"
        } else if raw == "LTX_NO_RESOURCES" {
            reason = "该条目暂无磁力 / ed2k 资源记录"
        } else if raw.contains("403") {
            reason = "云端暂未通过 LTX 过门（HTTP 403）"
        } else {
            reason = raw
        }
        linkError = "MOM-Cloud 暂未返回磁力 / ed2k：\(reason)。可稍后点击「刷新链接」重试。"
        MOMRuntimeLog.log("[LTX][Cloud] 详情链接未返回 code=\(item.code) error=\(raw)")
    }

}

// MARK: - 两行折叠标题

private struct LTXExpandableTitle: View {
    let text: String
    @State private var expanded = false
    @State private var needsExpand = false
    @State private var availableWidth: CGFloat = 0
    @Environment(\.sizeCategory) private var sizeCategory

    private var uiFont: UIFont {
        let size = UIFont.preferredFont(forTextStyle: .title3).pointSize
        return UIFont.systemFont(ofSize: size, weight: .semibold)
    }

    private func measure(width: CGFloat) {
        guard width > 1, !text.isEmpty else {
            if needsExpand { needsExpand = false }
            return
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: uiFont]
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes,
            context: nil
        )
        let twoLineHeight = ceil(uiFont.lineHeight * 2) + 2
        let result = rect.height > twoLineHeight
        if result != needsExpand { needsExpand = result }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(expanded ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear {
                                availableWidth = proxy.size.width
                                measure(width: proxy.size.width)
                            }
                            .onChange(of: proxy.size.width) { width in
                                availableWidth = width
                                measure(width: width)
                            }
                            .onChange(of: sizeCategory) { _ in
                                measure(width: availableWidth)
                            }
                    }
                )

            if needsExpand {
                Button {
                    withAnimation(Motion.control) {
                        expanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(expanded ? "收起" : "展开")
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Brand.accent)
                    .frame(minHeight: 32)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(expanded ? "收起标题" : "展开完整标题")
            }
        }
    }
}

// MARK: - 播放请求

struct LTXPlayRequest: Identifiable {
    let id = UUID()
    let item: LTXItem
    let mode: LTXPlayMode
    let preloadedPlan: MOMPlayerPlan?
}

enum LTXPlayMode {
    case pikPak
    case cloud115
}

// MARK: - 播放页（统一 MOMPlayerView：PikPak 秒播 / 115 云播）

struct LTXPlayerView: View {
    let request: LTXPlayRequest
    @Environment(\.dismiss) private var dismiss
    @AppStorage("mom.privacyMode") private var privacyMode = false

    private var item: LTXItem { request.item }

    var body: some View {
        MOMPlayerView(
            title: item.code,
            episode: 1,
            totalEpisodes: 1,
            autoNext: false,
            autoplay: true,
            showsCloseButton: true,
            closeSymbol: "xmark",
            resumeAt: 0,
            privacyMode: privacyMode,
            load: { _ in
                if let preloaded = request.preloadedPlan { return preloaded }
                return try await makePlan()
            },
            failureMapper: { error, status in
                Self.mapFailure(error, status: status)
            },
            onProgress: nil,
            onFinished: nil,
            onClose: { dismiss() },
            onPullDownClose: { dismiss() }
        )
    }

    private func makePlan() async throws -> MOMPlayerPlan {
        let link = item.primaryResource?.link.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? item.link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { throw LTXError.noLink }
        let store = PikPakAccountStore.shared
        guard store.isLoggedIn else { throw PikPakError.notLoggedIn }
        let client = store.activeClient()
        let started = Date()
        let result = try await client.playableStream(
            magnet: link,
            parentId: "",
            preferredQuality: nil,
            allowOfflineFallback: true,
            taskTimeout: 60
        )
        let headers = [
            "User-Agent": PikPakClient.userAgent,
            "Referer": "https://mypikpak.com/"
        ]
        let ext = (result.file.name as NSString).pathExtension.lowercased()
        let ordered = result.variants.sorted { lhs, rhs in
            if lhs.id == rhs.id { return false }
            if lhs.id == result.selected.id { return true }
            if rhs.id == result.selected.id { return false }
            return lhs.height > rhs.height
        }
        let sources: [MOMPlayerSource] = ordered.compactMap { variant in
            guard let url = URL(string: variant.url) else { return nil }
            let pathExt = url.pathExtension.lowercased()
            let isHLS = pathExt == "m3u8"
            let fastStart = !isHLS && (ext == "mp4" || ext == "mov" || pathExt == "mp4" || pathExt == "mov")
            return MOMPlayerSource(
                id: "ltx-\(item.code)-\(variant.id)",
                url: url,
                headers: headers,
                subtitleCode: item.code,
                subtitleTitle: item.displayTitle,
                label: "PikPak · \(variant.label) · \(result.usedOfflineFallback ? "离线回退" : "秒传")",
                fastStart: variant.isOrigin && fastStart
            )
        }
        guard !sources.isEmpty else {
            throw PikPakError.noPlayableFile("PikPak 未返回可播放的直链")
        }
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        MOMRuntimeLog.log("[LTX] PikPak 秒播计划已生成 code=\(item.code) file=\(result.file.name) variants=\(sources.count) offline=\(result.usedOfflineFallback) elapsed=\(elapsed)ms")
        let selectedLabel = result.selected.label
        return MOMPlayerPlan(
            episode: 1,
            totalEpisodes: 1,
            title: item.code,
            subtitle: "LTX 专区 · PikPak 网盘 · \(result.usedOfflineFallback ? "离线回退" : "秒传") · 当前 \(selectedLabel)",
            sources: sources
        )
    }

    private static func mapFailure(_ error: Error, status: Int) -> MOMPlayerFailure {
        if let pik = error as? PikPakError, case .notLoggedIn = pik {
            return MOMPlayerFailure(
                title: "尚未登录 PikPak 网盘",
                message: "请先前往「文件源 → 登录 PikPak 网盘」完成登录，再返回 LTX 专区播放。",
                canRetry: false,
                canSwitchLine: false
            )
        }
        if let ltx = error as? LTXError, case .noLink = ltx {
            return MOMPlayerFailure(
                title: "缺少资源链接",
                message: ltx.localizedDescription,
                canRetry: false,
                canSwitchLine: false
            )
        }
        return MOMPlayerFailure.generic(error, status: status)
    }
}