import SwiftUI
import UIKit
import MOMDesign
import MOMPlayer

// MARK: - 通用小组件

public struct PeachPosterImage: View {
    public let localPath: String
    public let remoteURL: String
    public let cornerRadius: CGFloat
    public let autoCrop: Bool
    public let trimBlackBars: Bool
    public let wideDVD: Bool
    public let aspectRatio: CGFloat
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?
    @State private var failed = false

    public init(localPath: String = "", remoteURL: String = "", cornerRadius: CGFloat = Radius.card,
                autoCrop: Bool = false, trimBlackBars: Bool = true, wideDVD: Bool = true, aspectRatio: CGFloat = 0.72) {
        self.localPath = localPath
        self.remoteURL = remoteURL
        self.cornerRadius = cornerRadius
        self.autoCrop = autoCrop
        self.trimBlackBars = trimBlackBars
        self.wideDVD = wideDVD
        self.aspectRatio = aspectRatio
    }

    public var body: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: privacyMode ? 22 : 0)
                    .animation(Motion.control, value: privacyMode)
            } else {
                Image(systemName: failed ? "photo.badge.exclamationmark" : "photo")
                    .font(.title3)
                    .foregroundStyle(TextColor.secondary)
            }
            if privacyMode, image != nil {
                PrivacyLockOverlay(minSize: 22, maxSize: 42)
            }
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: localPath + "|" + remoteURL + "|" + String(autoCrop)) { await load() }
    }

    private func prepared(_ raw: UIImage) async -> UIImage {
        guard autoCrop, trimBlackBars || wideDVD else { return raw }
        let trim = trimBlackBars
        let wide = wideDVD
        return await Task.detached(priority: .userInitiated) {
            PeachCoverCropRules.autoCropped(raw, trimBlackBars: trim, wideDVD: wide)
        }.value
    }

    private func load() async {
        if let cached = image { _ = cached; return }
        if !localPath.isEmpty, let local = UIImage(contentsOfFile: localPath) {
            let display = await prepared(local)
            await MainActor.run { image = display; failed = false }
            return
        }
        if Peach115OnlineArtifactSource.is115OnlineURL(remoteURL) {
            if let online = await Peach115OnlineArtifactLoader.shared.image(for: remoteURL) {
                let display = await prepared(online)
                await MainActor.run { image = display; failed = false }
            } else {
                await MainActor.run { failed = true }
            }
            return
        }
        guard let url = URL(string: remoteURL), !remoteURL.isEmpty else { await MainActor.run { failed = true }; return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("https://javranking.cc/", forHTTPHeaderField: "Referer")
        if let data = try? await URLSession.shared.data(for: request).0, let remote = UIImage(data: data) {
            let display = await prepared(remote)
            await MainActor.run { image = display; failed = false }
        } else {
            await MainActor.run { failed = true }
        }
    }
}

struct PeachSectionCard<Destination: View>: View {
    let title: String
    let subtitle: String
    let symbol: String
    let badge: String
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination()) {
            GlassCard(radius: Radius.card, padding: Space.md) {
                HStack(spacing: Space.sm) {
                    Image(systemName: symbol)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Brand.accentText)
                        .frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline).foregroundStyle(.primary)
                        Text(subtitle).font(.subheadline).foregroundStyle(TextColor.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if !badge.isEmpty {
                        Text(badge)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                    }
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(TextColor.secondary)
                }
            }
        }
        .buttonStyle(.momRowPress)
    }
}

// MARK: - 根页面

public struct PeachSection: View {
    @StateObject private var pipeline = PeachPipelineService.shared
    @StateObject private var library = PeachLibraryStore.shared
    @StateObject private var inbox = PeachScanInboxStore.shared
    @StateObject private var accounts = Peach115AccountStore.shared
    @StateObject private var uploads = Peach115UploadCoordinator.shared
    @StateObject private var actresses = PeachActressService.shared
    @StateObject private var recognition = PeachRecognitionService.shared

    public init() {}

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    header
                    statusCard
                    actionCard
                    if let recoverable = pipeline.recoverableSession {
                        recoverableCard(recoverable)
                    }
                    moduleList
                }
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.xs)
                .padding(.bottom, Space.xxl)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Peach")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.primary)
            Text("115 网盘 · 登录 · 扫描 · 识别 · 刮削 · 女优资料库 · 抽奖")
                .font(.subheadline)
                .foregroundStyle(TextColor.secondary)
        }
    }

    private var statusCard: some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack {
                    Text(pipeline.progress.running ? "任务进行中" : "流水线空闲")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer()
                    if pipeline.progress.running {
                        ProgressView().controlSize(.small)
                    }
                }
                Text(pipeline.progress.message)
                    .font(.subheadline)
                    .foregroundStyle(TextColor.secondary)
                if pipeline.progress.total > 0 {
                    ProgressView(value: Double(pipeline.progress.completed), total: Double(max(1, pipeline.progress.total)))
                        .tint(Brand.accentText)
                    Text("已完成 \(pipeline.progress.completed) / \(pipeline.progress.total) · 已有 \(pipeline.progress.existing) · 失败 \(pipeline.progress.failed)")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                }
                if pipeline.progress.scanPages > 0 || pipeline.progress.scanDirectories > 0 || pipeline.progress.scanTotal > 0 {
                    Text("已扫描 \(pipeline.progress.scanDirectories)/\(max(pipeline.progress.scanTotal, pipeline.progress.scanDirectories)) · 第 \(pipeline.progress.scanPages) 页 · 视频 \(pipeline.progress.scanFound) 条")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(TextColor.secondary)
                }
                Text("媒体库 \(library.items.count) 条 · 已入库 \(library.importedItems.count) 条 · 待刮削 \(library.unscrapedItems.count) 条 · 待读 115 产物 \(library.hydrationItems.count) 条")
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
            }
        }
    }

    private var actionCard: some View {
        GlassCard(radius: Radius.card, padding: Space.sm) {
            VStack(spacing: Space.xs) {
                HStack(spacing: Space.xs) {
                    actionButton(title: "扫描", symbol: "folder.badge.plus", disabled: pipeline.progress.running) { pipeline.startScan() }
                    actionButton(title: "入库", symbol: "tray.and.arrow.down.fill", disabled: pipeline.progress.running || (inbox.count == 0 && library.hydrationItems.isEmpty)) { pipeline.startImport() }
                }
                HStack(spacing: Space.xs) {
                    actionButton(title: "刮削", symbol: "sparkles", disabled: pipeline.progress.running || library.unscrapedItems.isEmpty) { pipeline.startScrapeOnly() }
                    actionButton(title: "全流程", symbol: "play.circle.fill", disabled: pipeline.progress.running) { pipeline.startFullPipeline() }
                }
                HStack(spacing: Space.xs) {
                    if pipeline.progress.running {
                        actionButton(title: "停止", symbol: "stop.circle", disabled: false, tint: Brand.accentControl) { pipeline.cancel() }
                    } else {
                        actionButton(title: "同步", symbol: "arrow.up.circle.fill", disabled: false) { pipeline.startSync() }
                    }
                    actionButton(title: "重新刮削", symbol: "arrow.clockwise", disabled: pipeline.progress.running || library.scrapedItems.isEmpty) { pipeline.rescrapeAll() }
                }
            }
        }
    }

    private func actionButton(title: String, symbol: String, disabled: Bool, tint: Color = Brand.accentControl, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(.borderedProminent)
        .tint(tint)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }

    private func recoverableCard(_ session: PeachPipelineSessionStore.RecoverableSession) -> some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("发现上次未完成的会话")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(session.scanActive ? "上次停留在扫描阶段" : "上次停留在刮削阶段（\(session.scrapeCompleted)/\(session.scrapeTotal)）")
                    .font(.subheadline)
                    .foregroundStyle(TextColor.secondary)
                HStack(spacing: Space.xs) {
                    Button("继续") { pipeline.adoptRecoverableSession() }
                        .buttonStyle(.borderedProminent)
                        .tint(Brand.accentControl)
                    Button("丢弃") { pipeline.discardRecoverableSession() }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private var moduleList: some View {
        VStack(spacing: Space.sm) {
            PeachSectionCard(title: "115 网盘", subtitle: "扫码登录 · 账号与挂载目录", symbol: "externaldrive.fill.badge.icloud", badge: accounts.accounts.isEmpty ? "未登录" : "\(accounts.accounts.count) 个账号") {
                Peach115View()
            }
            PeachSectionCard(title: "媒体库", subtitle: "扫描结果 · 刮削元数据 · 封面剧照", symbol: "rectangle.stack.fill", badge: "\(library.items.count)") {
                PeachLibraryView()
            }
            PeachSectionCard(title: "女优资料库", subtitle: "人物汇资料 · 头像库 · 别名与作品", symbol: "person.2.crop.square.stack.fill", badge: "\(actresses.savedProfiles.count)") {
                PeachActressListView()
            }
            PeachSectionCard(title: "抽奖", subtitle: "从已刮削的 115 媒体中随机抽取", symbol: "dice.fill", badge: "\(PeachMediaRandom.eligibleItems(library.items).count) 可抽") {
                PeachLuckyDrawView()
            }
            PeachSectionCard(title: "识图识别", subtitle: "本地视频截帧上传 AVScan 识别番号", symbol: "viewfinder", badge: "\(recognition.records.count)") {
                PeachRecognitionListView()
            }
            PeachSectionCard(title: "上传队列", subtitle: "NFO/封面/剧照写回 115 网盘", symbol: "arrow.up.circle.fill", badge: uploads.pendingCount > 0 ? "待传 \(uploads.pendingCount)" : "\(uploads.completedCount) 完成") {
                PeachUploadQueueView()
            }
            PeachSectionCard(title: "设置与诊诊", subtitle: "刮削/上传开关 · 并发 · 内存守卫 · 日志", symbol: "gearshape.fill", badge: "") {
                PeachSettingsView()
            }
        }
    }
}

// MARK: - 115 账号与登录

struct Peach115View: View {
    @StateObject private var store = Peach115AccountStore.shared
    @Namespace private var zoomNamespace
    @State private var directoryID = ""
    @State private var directoryName = ""
    @State private var message = ""

    var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    NavigationLink {
                        Peach115LoginView()
                            .momZoomDestination(id: "peach-115-login", in: zoomNamespace)
                    } label: {
                        Label("扫码登录 / 添加 115 账号", systemImage: "qrcode.viewfinder")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .momZoomSource(id: "peach-115-login", in: zoomNamespace)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Brand.accentControl)

                    if !message.isEmpty {
                        Text(message).font(.footnote).foregroundStyle(TextColor.secondary)
                    }

                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("账号").font(.headline).foregroundStyle(.primary)
                            if store.accounts.isEmpty {
                                Text("尚未登录 115 账号").font(.subheadline).foregroundStyle(TextColor.secondary)
                            }
                            ForEach(store.accounts) { account in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(account.nickname).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                        Text(account.userID.isEmpty ? account.id : "UID \(account.userID)").font(.caption).foregroundStyle(TextColor.secondary)
                                    }
                                    Spacer()
                                    if store.activeAccountID == account.id {
                                        Text("当前").font(.caption.weight(.semibold)).foregroundStyle(Brand.accentText)
                                    } else {
                                        Button("切换") { store.activeAccountID = account.id }
                                            .font(.caption.weight(.semibold))
                                    }
                                    Button(role: .destructive) { store.removeAccount(account.id) } label: {
                                        Image(systemName: "trash")
                                    }
                                    .accessibilityLabel("删除账号")
                                }
                                Divider()
                            }
                        }
                    }

                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("挂载目录").font(.headline).foregroundStyle(.primary)
                            Text("扫描会遍历已挂载的 115 目录；根目录 cid 为 0").font(.caption).foregroundStyle(TextColor.secondary)
                            if store.mounts.isEmpty {
                                Text("尚未挂载目录").font(.subheadline).foregroundStyle(TextColor.secondary)
                            }
                            ForEach(store.mounts) { mount in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(mount.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                        Text("cid \(mount.directoryID)").font(.caption).foregroundStyle(TextColor.secondary)
                                    }
                                    Spacer()
                                    Button(role: .destructive) { store.removeMount(mount) } label: { Image(systemName: "trash") }
                                        .accessibilityLabel("删除挂载")
                                }
                                Divider()
                            }
                            HStack(spacing: Space.xs) {
                                TextField("目录 cid", text: $directoryID)
                                    .textFieldStyle(.roundedBorder)
                                TextField("显示名称", text: $directoryName)
                                    .textFieldStyle(.roundedBorder)
                                Button("添加") {
                                    guard let account = store.activeAccount, !directoryID.trimmingCharacters(in: .whitespaces).isEmpty else {
                                        message = "请先登录账号并填写目录 cid"
                                        return
                                    }
                                    let cid = directoryID.trimmingCharacters(in: .whitespaces)
                                    store.addMount(accountID: account.id, directoryID: cid, name: directoryName.isEmpty ? "115 目录 \(cid)" : directoryName)
                                    directoryID = ""
                                    directoryName = ""
                                    message = "已添加挂载目录"
                                }
                                .buttonStyle(.bordered)
                            }
                            Button("添加根目录 (cid 0)") {
                                guard let account = store.activeAccount else { message = "请先登录账号"; return }
                                store.addMount(accountID: account.id, directoryID: "0", name: "115 根目录", path: "/")
                                message = "已添加根目录"
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .padding(Space.margin)
            }
        }
        .navigationTitle("115 网盘")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
    }
}

// 115 登录页已整文件重写至 Peach115LoginView.swift（三态 + 10 客户端身份 + 登录后目录挂载）。

// MARK: - 媒体库

struct PeachLibraryView: View {
    @StateObject private var library = PeachLibraryStore.shared
    @State private var query = ""
    @Namespace private var zoomNamespace
    private let columns = [GridItem(.flexible(), spacing: Space.sm), GridItem(.flexible(), spacing: Space.sm)]

    var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(spacing: Space.sm) {
                    TextField("搜索番号 / 标题 / 演员", text: $query)
                        .textFieldStyle(.roundedBorder)
                    if library.items.isEmpty {
                        GlassCard(radius: Radius.card, padding: Space.lg) {
                            Text("媒体库为空。请先在 Peach 首页执行扫描。")
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                        }
                    } else {
                        LazyVGrid(columns: columns, spacing: Space.sm) {
                            ForEach(library.search(query)) { item in
                                NavigationLink {
                                    PeachDetailView(itemID: item.id)
                                        .momZoomDestination(id: "peach-lib-\(item.id)", in: zoomNamespace)
                                } label: {
                                    PeachLibraryCard(
                                        item: item,
                                        zoomID: "peach-lib-\(item.id)",
                                        zoomNamespace: zoomNamespace
                                    )
                                }
                                .buttonStyle(.momRowPress)
                            }
                        }
                    }
                }
                .padding(Space.margin)
            }
        }
        .navigationTitle("媒体库")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
    }
}

struct PeachLibraryCard: View {
    let item: PeachLibraryItem
    var zoomID: String? = nil
    var zoomNamespace: Namespace.ID? = nil

    @ViewBuilder
    private var poster: some View {
        if let zoomID, let zoomNamespace {
            posterBase
                .momZoomSource(id: zoomID, in: zoomNamespace, cornerRadius: Radius.card)
        } else {
            posterBase
        }
    }

    private var posterBase: some View {
        PeachPosterImage(
            localPath: item.localPosterPath.isEmpty ? filePath(from: item.metadata.localPosterURLString) : item.localPosterPath,
            remoteURL: item.metadata.posterURLString,
            cornerRadius: Radius.card
        )
    }

    var body: some View {
        GlassCard(radius: Radius.card, padding: Space.xs) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                poster
                Text(item.metadata.title.isEmpty ? item.record.name : item.metadata.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                HStack {
                    Text(item.metadata.normalizedNumber.isEmpty ? (PeachFilenameCodeRules.code(fromFileName: item.record.name)) : item.metadata.normalizedNumber)
                        .font(.caption2)
                        .foregroundStyle(TextColor.secondary)
                    Spacer()
                    Text(item.status.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(item.status == .scraped ? Brand.accentText : TextColor.secondary)
                }
            }
        }
    }

    private func filePath(from urlString: String) -> String {
        guard let url = URL(string: urlString), url.isFileURL else { return "" }
        return url.path
    }
}

struct PeachPlayerView: View {
    let item: PeachLibraryItem
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @Environment(\.dismiss) private var dismiss
    @State private var errorText = ""

    private var displayTitle: String {
        item.metadata.title.isEmpty ? item.record.name : item.metadata.title
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if item.record.isSTRMIndexOnly {
                VStack(spacing: Space.md) {
                    Image(systemName: "doc.text")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.85))
                    Text("STRM 索引仅用于扫描入库与产物定位，不提供播放")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, Space.xl)
                    Button("关闭") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
            } else if item.record.source == .local {
                WMPlayerView(
                    title: displayTitle,
                    showsCloseButton: true,
                    privacyMode: privacyMode,
                    load: { _ in
                        let path = item.record.path
                        let source = MOMPlayerSource(
                            url: URL(fileURLWithPath: path),
                            localVideoPath: path,
                            subtitleCode: PeachFilenameCodeRules.code(fromFileName: item.record.name),
                            subtitleTitle: item.metadata.title,
                            label: "本地",
                            fastStart: true
                        )
                        return MOMPlayerPlan(title: displayTitle, sources: [source])
                    },
                    onClose: { dismiss() }
                )
            } else {
                WMPlayerView(
                    title: displayTitle,
                    showsCloseButton: true,
                    privacyMode: privacyMode,
                    load: { _ in
                        try await Self.makeCloudPlan(item: item, title: displayTitle)
                    },
                    onClose: { dismiss() }
                )
            }
            if !errorText.isEmpty {
                VStack(spacing: Space.xs) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(.yellow)
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, Space.lg)
                }
            }
        }
        .task {
            guard !item.record.isSTRMIndexOnly,
                  item.record.source == .cloud115,
                  item.record.remotePickCode.isEmpty,
                  item.record.remoteIdentifier.isEmpty else { return }
            errorText = "该 115 条目缺少 pickcode 与文件 ID，无法取链播放"
        }
    }

    /// 已刮削入库的 115 条目播放链路：
    /// downurl 取链（pickcode 缺失时按父目录 + fid 兜底）→ 每条线路换成本机回环网关租约 →
    /// AVPlayer 只访问 127.0.0.1，UA / Referer / 当次 Cookie 由网关统一注入，HLS 子清单与分片全部回环改写。
    private static func makeCloudPlan(item: PeachLibraryItem, title: String) async throws -> MOMPlayerPlan {
        var pickCode = item.record.remotePickCode
        if pickCode.isEmpty {
            pickCode = try await Peach115Client.shared.resolvePickCode(
                fileID: item.record.remoteIdentifier,
                directoryID: item.record.directoryIdentifier,
                accountID: item.record.accountID,
                fileName: item.record.name
            )
        }
        guard !pickCode.isEmpty else {
            throw PeachError.message("该 115 条目缺少 pickcode，无法取链播放；请重新扫描该目录后再试")
        }
        // 转码 HLS 优先（回环路径保留 .m3u8）；原文件直链作为回退源，直链 403 时由播放器自动换源。
        let links = try await Peach115Client.shared.resolvePlaybackCandidates(
            pickCode: pickCode,
            accountID: item.record.accountID,
            fallbackCookie: ""
        )
        guard !links.isEmpty else { throw PeachError.notFound("115 未返回可播放地址") }
        var sources: [MOMPlayerSource] = []
        for link in links {
            guard let remote = URL(string: link.urlString) else { continue }
            let label = link.qualityLabel.isEmpty ? "115" : link.qualityLabel
            let pathExt = remote.pathExtension.lowercased()
            let fastStart = pathExt == "mp4" || pathExt == "mov"
            if let lease = await PeachPlaybackGateway.shared.leaseAsync(for: remote, headers: link.headers) {
                sources.append(MOMPlayerSource(
                    url: lease.url,
                    subtitleCode: item.metadata.normalizedNumber,
                    subtitleTitle: item.metadata.title,
                    label: "\(label) · 回环",
                    fastStart: fastStart
                ))
            } else {
                // 网关未就绪（极少数端口争用）时保留直连兜底，至少不阻断播放。
                sources.append(MOMPlayerSource(
                    url: remote,
                    headers: link.headers,
                    subtitleCode: item.metadata.normalizedNumber,
                    subtitleTitle: item.metadata.title,
                    label: label,
                    fastStart: fastStart
                ))
            }
        }
        guard !sources.isEmpty else { throw PeachError.notFound("115 播放地址无效") }
        PeachLog("媒体库播放取链成功 pickcode=\(pickCode.prefix(8)) sources=\(sources.count)")
        return MOMPlayerPlan(title: title, sources: sources)
    }
}

// MARK: - 女优资料库
// MARK: - 女优资料库

struct PeachLibraryActressGroup: Identifiable, Equatable {
    let name: String
    let avatarURL: String
    let items: [PeachLibraryItem]
    var id: String { name }
    var primaryItem: PeachLibraryItem? { items.first }
    var codeSummary: String {
        let codes = items.prefix(2).map { item -> String in
            if !item.metadata.normalizedNumber.isEmpty { return item.metadata.normalizedNumber }
            return item.metadata.title.isEmpty ? item.record.name : item.metadata.title
        }
        return codes.joined(separator: " · ")
    }
}

/// 5.1 女优库：基于媒体库数据分组，顶部使用 iOS 原生 `.searchable` 搜索框（范围仅限媒体库）。
struct PeachActressListView: View {
    @StateObject private var library = PeachLibraryStore.shared
    @State private var query = ""
    @Namespace private var zoomNamespace

    private var allGroups: [PeachLibraryActressGroup] {
        var buckets: [String: [PeachLibraryItem]] = [:]
        var avatars: [String: String] = [:]
        for item in library.items {
            let names = item.metadata.actorNames
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            var seen = Set<String>()
            for name in names where seen.insert(name).inserted {
                buckets[name, default: []].append(item)
                if avatars[name] == nil {
                    if let url = item.metadata.actorAvatarURLStrings[name], !url.isEmpty {
                        avatars[name] = url
                    } else if let firstAvatar = item.metadata.actorAvatarURLStrings.values.first(where: { !$0.isEmpty }) {
                        avatars[name] = firstAvatar
                    }
                }
            }
        }
        return buckets.map { name, items in
            let ordered = items.sorted { $0.updatedAt > $1.updatedAt }
            return PeachLibraryActressGroup(name: name, avatarURL: avatars[name] ?? "", items: ordered)
        }
        .sorted { lhs, rhs in
            if lhs.items.count != rhs.items.count { return lhs.items.count > rhs.items.count }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private var filteredGroups: [PeachLibraryActressGroup] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return allGroups }
        return allGroups.filter { group in
            if group.name.localizedCaseInsensitiveContains(keyword) { return true }
            return group.items.contains { item in
                if item.metadata.normalizedNumber.localizedCaseInsensitiveContains(keyword) { return true }
                if item.metadata.title.localizedCaseInsensitiveContains(keyword) { return true }
                if item.record.name.localizedCaseInsensitiveContains(keyword) { return true }
                if item.metadata.originalTitle.localizedCaseInsensitiveContains(keyword) { return true }
                return item.metadata.actorNames.contains { $0.localizedCaseInsensitiveContains(keyword) }
            }
        }
    }

    var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.sm) {
                    if allGroups.isEmpty {
                        GlassCard(radius: Radius.card, padding: Space.md) {
                            VStack(alignment: .leading, spacing: Space.xs) {
                                Text("媒体库中暂无女优作品")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("完成媒体库扫描、刮削入库后，这里会按女优自动归类全部作品。")
                                    .font(.caption)
                                    .foregroundStyle(TextColor.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else if filteredGroups.isEmpty {
                        GlassCard(radius: Radius.card, padding: Space.md) {
                            VStack(alignment: .leading, spacing: Space.xs) {
                                Text("媒体库中没有匹配「\(query)」的女优或作品")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("当前搜索范围为已入库媒体库的女优名、番号与作品标题。")
                                    .font(.caption)
                                    .foregroundStyle(TextColor.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        ForEach(filteredGroups) { group in
                            NavigationLink {
                                PeachActressDetailView(name: group.name)
                                    .momZoomDestination(id: "actress-row-\(group.id)", in: zoomNamespace)
                            } label: {
                                actressRow(group)
                                    .momZoomSource(id: "actress-row-\(group.id)", in: zoomNamespace, cornerRadius: Radius.card)
                            }
                            .buttonStyle(.momRowPress)
                        }
                    }
                }
                .padding(Space.margin)
                .transaction { transaction in
                    // 退出搜索时导航栏抽屉收起会隐式触发布局动画；禁用内容区隐式动画，
                    // 避免「媒体库中暂无女优作品」卡片先向上闪动再回原位。
                    transaction.animation = nil
                }
            }
            .scrollDismissesKeyboardImmediatelyIfAvailable()
        }
        // 挂在页面根 ZStack 而非 ScrollView 内部：搜索框展开/收起只调整系统导航栏抽屉，
        // 不再带动内容安全区与滚动偏移，退搜后卡片位置保持稳定。
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "搜索媒体库女优、番号或作品"
        )
        .transaction { transaction in
            transaction.animation = nil
        }
        .navigationTitle("女优库")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
    }

    private func actressRow(_ group: PeachLibraryActressGroup) -> some View {
        GlassCard(radius: Radius.card, padding: Space.xs) {
            HStack(spacing: Space.sm) {
                ZStack(alignment: .bottomTrailing) {
                    if group.avatarURL.isEmpty {
                        PeachPosterImage(
                            localPath: group.primaryItem?.effectivePosterPath ?? "",
                            remoteURL: group.primaryItem?.effectiveRemotePosterURLString ?? "",
                            cornerRadius: 18
                        )
                        .frame(width: 58, height: 76)
                    } else {
                        PeachPosterImage(localPath: "", remoteURL: group.avatarURL, cornerRadius: 29)
                            .frame(width: 58, height: 58)
                    }
                    Text("\(group.items.count)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.black.opacity(0.62)))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(group.items.count) 部媒体库作品")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(TextColor.secondary)
                    if !group.codeSummary.isEmpty {
                        Text(group.codeSummary)
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(1)
                    }
                    if let primary = group.primaryItem {
                        Text(primary.metadata.effectiveTitle)
                            .font(.caption2)
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(TextColor.secondary)
            }
        }
    }
}

private enum PeachActressWorksLayout {
    static let columns = [
        GridItem(.flexible(minimum: 0), spacing: Space.sm),
        GridItem(.flexible(minimum: 0), spacing: Space.sm)
    ]
    static let posterAspectRatio: CGFloat = 3.0 / 4.0
    static let coverCornerRadius: CGFloat = Radius.row
    static let cardCornerRadius: CGFloat = Radius.card
}

private struct PeachActressWorkCover: View {
    let localPath: String
    let remoteURL: String
    let autoCrop: Bool

    var body: some View {
        Color.clear
            .aspectRatio(PeachActressWorksLayout.posterAspectRatio, contentMode: .fit)
            .overlay {
                PeachFillImage(
                    localPath: localPath,
                    remoteURL: remoteURL,
                    cornerRadius: PeachActressWorksLayout.coverCornerRadius,
                    autoCrop: autoCrop
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: PeachActressWorksLayout.coverCornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: PeachActressWorksLayout.coverCornerRadius, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}

struct PeachActressDetailView: View {
    let name: String
    @StateObject private var service = PeachActressService.shared
    @Namespace private var zoomNamespace
    @State private var profile: PeachActressProfile?
    @State private var works: [PeachActressWork] = []
    @State private var isLoading = true
    @State private var status = ""
    @StateObject private var library = PeachLibraryStore.shared

    private var libraryItems: [PeachLibraryItem] {
        library.items.filter { item in
            item.metadata.actorNames.contains { $0.localizedCaseInsensitiveCompare(name) == .orderedSame || $0.localizedCaseInsensitiveContains(name) || name.localizedCaseInsensitiveContains($0) }
        }
    }

    var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    if let profile {
                        HStack(alignment: .top, spacing: Space.md) {
                            PeachPosterImage(localPath: "", remoteURL: profile.avatarURL, cornerRadius: Radius.card)
                                .frame(width: 110, height: 140)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(profile.name).font(.title3.weight(.semibold)).foregroundStyle(.primary)
                                if !profile.aliases.isEmpty {
                                    Text(profile.aliases.joined(separator: " / ")).font(.caption).foregroundStyle(TextColor.secondary)
                                }
                                if !profile.birthday.isEmpty { Text("生日：\(profile.birthday)").font(.caption).foregroundStyle(TextColor.secondary) }
                                if !profile.height.isEmpty { Text("身高：\(profile.height)").font(.caption).foregroundStyle(TextColor.secondary) }
                                if !profile.measurements.isEmpty { Text("三围：\(profile.measurements)").font(.caption).foregroundStyle(TextColor.secondary) }
                                if !profile.country.isEmpty { Text("出生地：\(profile.country)").font(.caption).foregroundStyle(TextColor.secondary) }
                                Button(profile.saved ? "取消收藏女优" : "收藏到女优资料库") {
                                    if profile.saved { service.remove(profile) } else { service.save(profile) }
                                    self.profile = service.cachedProfile(for: profile.name) ?? profile
                                }
                                .buttonStyle(.bordered)
                                .padding(.top, Space.xxs)
                            }
                        }
                        if !profile.bio.isEmpty {
                            GlassCard(radius: Radius.card, padding: Space.md) {
                                Text(profile.bio).font(.subheadline).foregroundStyle(.primary)
                            }
                        }
                    } else if isLoading {
                        ProgressView("正在查询人物汇资料…")
                    } else {
                        Text(status.isEmpty ? "未找到女优资料" : status).foregroundStyle(TextColor.secondary)
                    }

                    if !libraryItems.isEmpty {
                        Text("媒体库作品（\(libraryItems.count)）").font(.headline).foregroundStyle(.primary)
                        LazyVGrid(columns: PeachActressWorksLayout.columns, spacing: Space.sm) {
                            ForEach(libraryItems) { item in
                                NavigationLink {
                                    PeachDetailView(itemID: item.id)
                                        .momZoomDestination(id: "actor-library-item-\(item.id)", in: zoomNamespace)
                                } label: {
                                    VStack(alignment: .leading, spacing: Space.xxs) {
                                        PeachActressWorkCover(
                                            localPath: item.effectivePosterPath,
                                            remoteURL: item.effectiveRemotePosterURLString,
                                            autoCrop: item.autoCropEnabled
                                        )
                                        .momZoomSource(
                                            id: "actor-library-item-\(item.id)",
                                            in: zoomNamespace,
                                            cornerRadius: PeachActressWorksLayout.coverCornerRadius
                                        )
                                        Text(item.metadata.normalizedNumber.isEmpty ? item.metadata.effectiveTitle : item.metadata.normalizedNumber)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(Brand.accentText)
                                            .lineLimit(1)
                                        Text(item.metadata.effectiveTitle)
                                            .font(.caption2)
                                            .foregroundStyle(TextColor.secondary)
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.momRowPress)
                            }
                        }
                    }

                    if !works.isEmpty {
                        Text("作品（\(works.count)）").font(.headline).foregroundStyle(.primary)
                        LazyVGrid(columns: PeachActressWorksLayout.columns, spacing: Space.sm) {
                            ForEach(works) { work in
                                GlassCard(radius: PeachActressWorksLayout.cardCornerRadius, padding: Space.xs) {
                                    VStack(alignment: .leading, spacing: Space.xxs) {
                                        PeachActressWorkCover(localPath: "", remoteURL: work.coverURL, autoCrop: true)
                                        Text(work.code).font(.caption.weight(.semibold)).foregroundStyle(Brand.accentText)
                                        Text(work.title)
                                            .font(.caption)
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                }
                .padding(Space.margin)
            }
        }
        .navigationTitle("女优资料")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .task {
            isLoading = true
            let result = await service.lookup(name: name)
            let loadedWorks = await service.works(for: name)
            await MainActor.run {
                profile = result
                works = loadedWorks
                if result == nil { status = "人物汇索引与头像目录中都没有匹配项" }
                isLoading = false
            }
        }
    }
}

// MARK: - 识图记录

struct PeachRecognitionListView: View {
    @StateObject private var service = PeachRecognitionService.shared

    var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.sm) {
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text("识别来源").font(.headline).foregroundStyle(.primary)
                            ForEach(service.sources) { source in
                                HStack {
                                    Text(source.name).font(.subheadline).foregroundStyle(.primary)
                                    Spacer()
                                    Text(source.enabled ? "已启用" : "停用").font(.caption).foregroundStyle(TextColor.secondary)
                                }
                                Text(source.note).font(.caption).foregroundStyle(TextColor.secondary)
                            }
                        }
                    }
                    if service.records.isEmpty {
                        GlassCard(radius: Radius.card, padding: Space.md) {
                            Text("暂无识图记录。请到媒体库详情页对本地视频执行「截帧识图」。")
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                        }
                    } else {
                        ForEach(service.records) { record in
                            GlassCard(radius: Radius.card, padding: Space.xs) {
                                HStack(spacing: Space.sm) {
                                    PeachPosterImage(localPath: record.framePath, remoteURL: "", cornerRadius: Radius.card)
                                        .frame(width: 70, height: 92)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(record.code.isEmpty ? "未识别" : record.code)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(Brand.accentText)
                                        Text(String(format: "置信度 %.0f%%", record.confidence * 100))
                                            .font(.caption)
                                            .foregroundStyle(TextColor.secondary)
                                        Text(record.ocrText).font(.caption).foregroundStyle(TextColor.secondary).lineLimit(2)
                                    }
                                    Spacer(minLength: 0)
                                    Button(role: .destructive) { service.remove(id: record.id) } label: { Image(systemName: "trash") }
                                        .accessibilityLabel("删除记录")
                                }
                            }
                        }
                    }
                }
                .padding(Space.margin)
            }
        }
        .navigationTitle("识图记录")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
    }
}

// MARK: - 上传队列

struct PeachUploadQueueView: View {
    @StateObject private var coordinator = Peach115UploadCoordinator.shared

    var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.sm) {
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("上传队列").font(.headline).foregroundStyle(.primary)
                            Text("待整理 \(coordinator.pendingCount) · 上传中 \(coordinator.uploadingCount) · 已完成 \(coordinator.completedCount) · 失败 \(coordinator.failedCount)")
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                            if let until = coordinator.circuitBreakerUntil, until > Date() {
                                Text("405 熔断冷却中，约 \(Int(until.timeIntervalSinceNow)) 秒后恢复")
                                    .font(.caption)
                                    .foregroundStyle(Brand.accentText)
                            }
                            HStack(spacing: Space.xs) {
                                Button("恢复全部") { coordinator.resumeAll() }.buttonStyle(.borderedProminent).tint(Brand.accentControl)
                                Button("停止") { coordinator.stopAll() }.buttonStyle(.bordered)
                                Button("清理已完成") { coordinator.clearCompleted() }.buttonStyle(.bordered)
                            }
                        }
                    }
                    if coordinator.tasks.isEmpty {
                        GlassCard(radius: Radius.card, padding: Space.md) {
                            Text("暂无上传任务。115 刮削成功后会自动入队。")
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                        }
                    } else {
                        ForEach(coordinator.tasks.sorted { $0.updatedAt > $1.updatedAt }) { task in
                            GlassCard(radius: Radius.card, padding: Space.sm) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(task.code.isEmpty ? task.videoName : task.code)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text(task.state.title).font(.caption.weight(.semibold)).foregroundStyle(Brand.accentText)
                                    }
                                    Text("文件 \(task.files.count) 个 · 尝试 \(task.attempts) 次").font(.caption).foregroundStyle(TextColor.secondary)
                                    if !task.message.isEmpty {
                                        Text(task.message).font(.caption).foregroundStyle(TextColor.secondary).lineLimit(2)
                                    }
                                    HStack(spacing: Space.xs) {
                                        if task.state == .failed || task.state == .blocked {
                                            Button("重试") { coordinator.retry(task.id) }.buttonStyle(.bordered)
                                        }
                                        if task.state != .uploading {
                                            Button(role: .destructive) { coordinator.remove(task.id) } label: { Text("删除") }.buttonStyle(.bordered)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(Space.margin)
            }
        }
        .navigationTitle("上传队列")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
    }
}

// MARK: - 设置与日志

struct PeachSettingsView: View {
    @StateObject private var settings = PeachSettingsStore.shared
    @StateObject private var memory = PeachMemoryGovernor.shared
    @StateObject private var diagnostics = PeachDiagnostics.shared

    var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("扫描来源").font(.headline).foregroundStyle(.primary)
                            Picker("扫描来源", selection: Binding(
                                get: { settings.config.fileSource },
                                set: { value in settings.update { $0.fileSource = value } }
                            )) {
                                Text("全部").tag("all")
                                Text("仅本地").tag("local")
                                Text("仅 115").tag("cloud115")
                            }
                            .pickerStyle(.segmented)
                            Toggle("刮削完成后自动上传产物到 115", isOn: Binding(
                                get: { settings.config.autoUploadArtifacts },
                                set: { value in settings.update { $0.autoUploadArtifacts = value } }
                            ))
                            Stepper("并发上限：\(settings.config.maxConcurrent)", value: Binding(
                                get: { settings.config.maxConcurrent },
                                set: { value in settings.update { $0.maxConcurrent = min(16, max(1, value)) } }
                            ), in: 1...16)
                        }
                    }

                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("刮削产物").font(.headline).foregroundStyle(.primary)
                            artifactToggle("NFO", scrape: \.scrapeNFO, upload: \.uploadNFO)
                            artifactToggle("封面", scrape: \.scrapePoster, upload: \.uploadPoster)
                            artifactToggle("剧照", scrape: \.scrapeStill, upload: \.uploadStill)
                            artifactToggle("中文字幕", scrape: \.scrapeSubtitle, upload: \.uploadSubtitle)
                        }
                    }

                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text("内存守卫与看门狗").font(.headline).foregroundStyle(.primary)
                            Text("可用 \(memory.snapshot.availableMB)MB / 总 \(memory.snapshot.totalMB)MB · 进程 \(memory.snapshot.processMB)MB")
                                .font(.caption).foregroundStyle(TextColor.secondary)
                            Text("刮削并发 \(memory.snapshot.scrapeConcurrency) · 内存允许上传并发 \(memory.snapshot.uploadConcurrency) · 剧照长边 \(memory.snapshot.stillMaxEdge)px")
                                .font(.caption).foregroundStyle(TextColor.secondary)
                            Text("判定：\(memory.snapshot.reason) · 看门狗超时 \(PeachWatchdog.shared.totalTimeouts) 次")
                                .font(.caption).foregroundStyle(TextColor.secondary)
                        }
                    }

                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            HStack {
                                Text("运行日志（\(diagnostics.entries.count)）").font(.headline).foregroundStyle(.primary)
                                Spacer()
                                Button("清空") { diagnostics.clear() }.buttonStyle(.bordered)
                            }
                            if diagnostics.entries.isEmpty {
                                Text("暂无日志").font(.caption).foregroundStyle(TextColor.secondary)
                            } else {
                                ForEach(diagnostics.entries.suffix(80).reversed()) { entry in
                                    Text(entry.formatted)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(TextColor.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                }
                .padding(Space.margin)
            }
        }
        .navigationTitle("设置与诊断")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
    }

    private func artifactToggle(_ title: String, scrape: WritableKeyPath<PeachArtifactConfig, Bool>, upload: WritableKeyPath<PeachArtifactConfig, Bool>) -> some View {
        HStack {
            Text(title).font(.subheadline).foregroundStyle(.primary)
            Spacer()
            Toggle("刮削", isOn: Binding(
                get: { settings.config.artifactConfig[keyPath: scrape] },
                set: { value in settings.update { $0.artifactConfig[keyPath: scrape] = value } }
            ))
            .labelsHidden()
            Text("上传").font(.caption).foregroundStyle(TextColor.secondary)
            Toggle("上传", isOn: Binding(
                get: { settings.config.artifactConfig[keyPath: upload] },
                set: { value in settings.update { $0.artifactConfig[keyPath: upload] = value } }
            ))
            .labelsHidden()
        }
    }
}


private extension View {
    @ViewBuilder
    func scrollDismissesKeyboardImmediatelyIfAvailable() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollDismissesKeyboard(.immediately)
        } else {
            self
        }
    }
}
