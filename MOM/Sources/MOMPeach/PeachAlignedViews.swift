import SwiftUI
import UIKit
import UniformTypeIdentifiers
import MOMDesign
import MOMPikPak

// MARK: - 通用的填充封面（Aspect Fill，专供 5.1 风格 Hero / 随机卡片）

public struct PeachFillImage: View {
    let localPath: String
    let remoteURL: String
    let cornerRadius: CGFloat
    var autoCrop: Bool = false
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?
    @State private var failed = false

    public init(localPath: String = "", remoteURL: String = "", cornerRadius: CGFloat = 0, autoCrop: Bool = false) {
        self.localPath = localPath
        self.remoteURL = remoteURL
        self.cornerRadius = cornerRadius
        self.autoCrop = autoCrop
    }

    public init(item: PeachLibraryItem, cornerRadius: CGFloat = 0) {
        self.localPath = item.effectivePosterPath
        self.remoteURL = item.effectiveRemotePosterURLString
        self.cornerRadius = cornerRadius
        self.autoCrop = item.autoCropEnabled
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.primary.opacity(0.06)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .blur(radius: privacyMode ? 22 : 0)
                        .animation(Motion.control, value: privacyMode)
                } else {
                    Image(systemName: failed ? "photo.badge.exclamationmark" : "photo")
                        .font(.title3)
                        .foregroundStyle(TextColor.secondary)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .task(id: localPath + "|" + remoteURL + "|" + (autoCrop ? "autoCrop" : "raw")) { await load() }
    }

    private func load() async {
        if !localPath.isEmpty, let local = UIImage(contentsOfFile: localPath) {
            let display = autoCrop ? await Task.detached(priority: .userInitiated) { PeachCoverCropRules.autoCropped(local) }.value : local
            await MainActor.run {
                image = display
                failed = false
            }
            return
        }
        if Peach115OnlineArtifactSource.is115OnlineURL(remoteURL) {
            if let online = await Peach115OnlineArtifactLoader.shared.image(for: remoteURL) {
                let display = autoCrop ? await Task.detached(priority: .userInitiated) { PeachCoverCropRules.autoCropped(online) }.value : online
                await MainActor.run {
                    image = display
                    failed = false
                }
            } else {
                await MainActor.run { failed = true }
            }
            return
        }
        guard let url = URL(string: remoteURL), !remoteURL.isEmpty else {
            await MainActor.run { failed = true }
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("https://javranking.cc/", forHTTPHeaderField: "Referer")
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            if let remote = UIImage(data: data) {
                let display = autoCrop ? await Task.detached(priority: .userInitiated) { PeachCoverCropRules.autoCropped(remote) }.value : remote
                await MainActor.run {
                    image = display
                    failed = false
                }
            } else {
                await MainActor.run { failed = true }
            }
        } catch {
            await MainActor.run { failed = true }
        }
    }
}

// MARK: - 原生液态玻璃胶囊按钮底

struct PeachGlassPillModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    Capsule().fill(scheme == .dark ? Color(hex: 0x1E1E24) : Color(hex: 0xFFFFFF))
                )
                .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

public struct PeachNavigationContainer<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            if #available(iOS 16.0, *) {
                NavigationStack { content }
            } else {
                NavigationView { content }
                    .navigationViewStyle(.stack)
            }
        }
    }
}

// MARK: - 公开子页面包装（供 MOM 壳层与设置页复用内部页面）

public struct PeachMediaDetailScreen: View {
    public let itemID: String

    public init(itemID: String) {
        self.itemID = itemID
    }

    public var body: some View {
        PeachDetailView(itemID: itemID)
    }
}

public struct PeachPerformerLibraryScreen: View {
    public init() {}

    public var body: some View {
        PeachActressListView()
    }
}

public struct PeachLuckyDrawScreen: View {
    public init() {}

    public var body: some View {
        PeachLuckyDrawView()
    }
}

public struct PeachRecognitionRecordsScreen: View {
    public init() {}

    public var body: some View {
        PeachRecognitionListView()
    }
}

public struct PeachAllMediaLibraryScreen: View {
    public init() {}

    public var body: some View {
        PeachLibraryView()
    }
}

public struct PeachUploadQueueScreen: View {
    public init() {}

    public var body: some View {
        PeachUploadQueueView()
    }
}

public enum PeachLibraryListFilter: Sendable {
    case all
    case scraped
    case unscraped

    var title: String {
        switch self {
        case .all: return "全部作品"
        case .scraped: return "馆藏作品"
        case .unscraped: return "未刮削"
        }
    }

    func includes(_ item: PeachLibraryItem) -> Bool {
        switch self {
        case .all: return item.status == .scraped
        case .scraped: return item.isFavorite
        case .unscraped: return item.status == .unscraped || item.status == .failed
        }
    }
}

public struct PeachFilteredLibraryScreen: View {
    @StateObject private var library = PeachLibraryStore.shared
    @State private var query = ""
    @Namespace private var zoomNamespace
    public let filter: PeachLibraryListFilter

    public init(filter: PeachLibraryListFilter) {
        self.filter = filter
    }

    private let columns = [
        GridItem(.flexible(), spacing: Space.sm),
        GridItem(.flexible(), spacing: Space.sm)
    ]

    private var visibleItems: [PeachLibraryItem] {
        let base = library.search(query).filter { filter.includes($0) }
        switch filter {
        case .all: return base
        case .scraped: return base.sorted { $0.updatedAt > $1.updatedAt }
        case .unscraped: return base.sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(spacing: Space.sm) {
                    if visibleItems.isEmpty {
                        GlassCard(radius: Radius.card, padding: Space.lg) {
                            Text(emptyText)
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                        }
                    } else {
                        LazyVGrid(columns: columns, spacing: Space.sm) {
                            ForEach(visibleItems) { item in
                                NavigationLink {
                                    PeachDetailView(itemID: item.id)
                                        .momZoomDestination(id: "peach-filter-\(item.id)", in: zoomNamespace)
                                } label: {
                                    libraryCard(item)
                                }
                                .buttonStyle(.momRowPress)
                            }
                        }
                    }
                }
                .padding(Space.margin)
            }
            .searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索媒体库作品、番号或演员"
            )
        }
        .navigationTitle(filter.title)
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
    }

    private var emptyText: String {
        switch filter {
        case .unscraped: return "暂无待刮削条目。请先在任务中心执行「扫描与入库」。"
        case .scraped: return "暂无馆藏作品。在作品详情页点击「喜欢」后才会归入馆藏。"
        case .all: return "媒体库暂无已刮削作品。请先在任务中心完成扫描与刮削。"
        }
    }

    private func libraryCard(_ item: PeachLibraryItem) -> some View {
        GlassCard(radius: Radius.card, padding: Space.xs) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                PeachPosterImage(
                    localPath: item.effectivePosterPath,
                    remoteURL: item.effectiveRemotePosterURLString,
                    cornerRadius: Radius.card,
                    autoCrop: item.autoCropEnabled
                )
                .momZoomSource(
                    id: "peach-filter-\(item.id)",
                    in: zoomNamespace,
                    cornerRadius: Radius.card
                )
                Text(item.metadata.title.isEmpty ? item.record.name : item.metadata.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                HStack {
                    Text(item.metadata.normalizedNumber.isEmpty ? (PeachFilenameCodeRules.code(fromFileName: item.record.name)) : item.metadata.normalizedNumber)
                        .font(.caption2)
                        .foregroundStyle(TextColor.secondary)
                    Spacer()
                }
            }
        }
    }

    private func posterPath(_ item: PeachLibraryItem) -> String {
        if !item.localPosterPath.isEmpty { return item.localPosterPath }
        if let url = URL(string: item.metadata.localPosterURLString), url.isFileURL { return url.path }
        return ""
    }
}

public struct PeachUnscrapedScreen: View {
    public init() {}

    public var body: some View {
        PeachUnscrapedListView()
    }
}

public struct PeachCollectionHubScreen: View {
    @StateObject private var library = PeachLibraryStore.shared
    @Namespace private var zoomNamespace

    public init() {}

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    GlassCardGroup(radius: Radius.card, padding: Space.sm) {
                        VStack(spacing: 0) {
                            NavigationLink {
                                PeachFilteredLibraryScreen(filter: .scraped)
                                    .momZoomDestination(id: "peach-lists-scraped", in: zoomNamespace)
                            } label: {
                                listRow(
                                    title: "馆藏作品",
                                    subtitle: "\(library.favoriteItems.count) 部已喜欢收藏",
                                    symbol: "books.vertical.fill"
                                )
                                .momZoomSource(id: "peach-lists-scraped", in: zoomNamespace)
                            }
                            .buttonStyle(.momRowPress)
                            Divider()
                            NavigationLink {
                                PeachFilteredLibraryScreen(filter: .all)
                                    .momZoomDestination(id: "peach-lists-all", in: zoomNamespace)
                            } label: {
                                listRow(
                                    title: "全部作品",
                                    subtitle: "\(library.scrapedItems.count) 条作品",
                                    symbol: "rectangle.stack.fill"
                                )
                                .momZoomSource(id: "peach-lists-all", in: zoomNamespace)
                            }
                            .buttonStyle(.momRowPress)
                        }
                    }
                    Text("抽奖历史与已入库产物由媒体库统一管理；清单入口与 5.1 媒体库「清单」一致。")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                }
                .padding(Space.margin)
            }
        }
        .navigationTitle("我的清单")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
    }

    private func listRow(title: String, subtitle: String, symbol: String) -> some View {
        HStack(spacing: Space.sm) {
            MOMRowIcon(symbol: symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(TextColor.secondary)
        }
        .momCardRow()
        .contentShape(Rectangle())
    }
}

// MARK: - 5.1 风格任务中心（设置页 section 0「媒体任务」内嵌）

public struct PeachTaskCenterPanel: View {
    @State private var isScanMode = true
    @State private var panelVisible = false

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            PeachTaskStatusText()
                .frame(maxWidth: .infinity, alignment: .leading)
            // 进度/恢复卡与状态文案各自独立观察 pipeline：
            // 扫描进度高频刷新时，本面板与下面的任务入口（GlassCard + 5 个 NavigationLink）完全不重算。
            PeachTaskProgressSection(isScanMode: $isScanMode, panelVisible: $panelVisible)
            PeachTaskRowsCard(isScanMode: $isScanMode, panelVisible: $panelVisible)
        }
    }
}

private struct PeachTaskStatusText: View {
    @StateObject private var pipeline = PeachPipelineService.shared

    var body: some View {
        Text(statusLine)
            .font(.footnote)
            .foregroundStyle(TextColor.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private var statusLine: String {
        let progress = pipeline.progress
        let activeStates: Set<String> = ["scanning", "scraping", "success", "failed", "cancelled", "pendingAction", "cancelling"]
        if !progress.message.isEmpty && activeStates.contains(progress.state) {
            return progress.message
        }
        if progress.running {
            return "任务进行中"
        }
        return "就绪 · 依次执行扫描与入库、刮削与同步，或查看识图记录"
    }
}

private struct PeachTaskProgressSection: View {
    @StateObject private var pipeline = PeachPipelineService.shared
    @StateObject private var uploads = Peach115UploadCoordinator.shared
    @Binding var isScanMode: Bool
    @Binding var panelVisible: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            if let recoverable = pipeline.recoverableSession {
                recoveryCard(recoverable)
            }
            if panelVisible || pipeline.progress.running {
                progressCard
            }
        }
        .onChange(of: pipeline.progress.running) { running in
            if running { panelVisible = true }
        }
    }

    private func recoveryCard(_ session: PeachPipelineSessionStore.RecoverableSession) -> some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("发现上次未完成的会话")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(session.scanActive
                     ? (session.scanTotal > 0
                        ? "上次停留在扫描阶段（已扫描 \(session.scanDirectories)/\(session.scanTotal) · 视频 \(session.scanFound) 条），可继续从断点续扫。"
                        : "上次停留在扫描阶段（已发现视频 \(session.scanFound) 条），可继续从断点续扫。")
                     : "上次停留在刮削阶段（\(session.scrapeCompleted)/\(session.scrapeTotal)），可继续从断点续刮。")
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                HStack(spacing: Space.xs) {
                    Button("继续") {
                        panelVisible = true
                        pipeline.adoptRecoverableSession()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Brand.accentControl)
                    Button("取消") {
                        pipeline.discardRecoverableSession()
                    }
                    .buttonStyle(.bordered)
                }
                .font(.footnote.weight(.semibold))
            }
        }
    }

    private var uploadSummaryText: String? {
        let tasks = uploads.tasks
        guard !tasks.isEmpty else { return nil }
        let active = tasks.filter { [.pending, .staging, .ready, .uploading].contains($0.state) }.count
        let done = tasks.filter { $0.state == .completed }.count
        let failed = tasks.filter { $0.state == .failed || $0.state == .blocked }.count
        if active == 0 && done == 0 && failed == 0 { return nil }
        return "115 同步队列：待传 \(active) · 已完成 \(done) · 失败 \(failed)（刮削每完成 1 条即入队）"
    }

    private var progressCard: some View {
        let progress = pipeline.progress
        let running = progress.running
        // 入库读取（operation 以「入库」开头）独立于扫描/刮削队列；扫描中 operation 为「扫描」「扫描与入库」「扫描并入库」。
        let importOperation = progress.operation.hasPrefix("入库")
        let reading115 = progress.state == "reading115"
        let scanOperation = progress.operation.contains("扫描") || importOperation
        let showingResult = !running && progress.state == "success" && (scanOperation == isScanMode)
        let paused = !running && progress.state == "cancelled"
        let title: String
        if running {
            title = progress.operation.isEmpty ? (isScanMode ? "扫描与入库" : "刮削与同步") : progress.operation
        } else if paused {
            title = importOperation ? "入库已暂停" : (scanOperation ? "扫描已暂停" : "刮削已暂停")
        } else if showingResult {
            title = isScanMode ? (importOperation ? "入库完成" : "扫描完成") : "刮削完成"
        } else {
            title = isScanMode ? "扫描待开始" : "刮削待开始"
        }
        let scanCompleted = progress.state == "success" && scanOperation
        let countText: String
        if running {
            if importOperation {
                if reading115 {
                    countText = "已读取 115 产物 \(progress.completed)/\(max(progress.total, 1)) · 失败 \(progress.failed)"
                } else if progress.total > 0 {
                    countText = "已写入媒体库 \(progress.completed)/\(progress.total)"
                } else {
                    countText = "正在写入媒体库…"
                }
            } else if scanCompleted {
                countText = "已发现 \(progress.scanFound) · 扫描已完成"
            } else if scanOperation {
                if progress.scanPages > 0 || progress.scanDirectories > 0 || progress.scanQueuedDirectories > 0 || progress.scanDiscoveredDirectories > 0 || progress.scanTotal > 0 {
                    countText = "已扫描 \(progress.scanDirectories)/\(progress.scanTotal)"
                } else if progress.total > 0 {
                    countText = "已处理 \(progress.completed) / 总数 \(progress.total)"
                } else {
                    countText = "已扫描 0/0"
                }
            } else {
                countText = "已完成 \(progress.completed) / 总数 \(progress.total) · 失败 \(progress.failed)"
            }
        } else if paused {
            if importOperation {
                countText = "已读取 115 产物 \(progress.completed)/\(max(progress.total, 1)) · 失败 \(progress.failed)"
            } else if scanOperation {
                countText = "已扫描 \(progress.scanDirectories)/\(max(progress.scanTotal, progress.scanDiscoveredDirectories, progress.scanDirectories))"
            } else {
                countText = "已完成 \(progress.completed) / 总数 \(progress.total) · 失败 \(progress.failed)"
            }
        } else if showingResult {
            if importOperation {
                if progress.total > 0 {
                    countText = "已入库 \(progress.importedCount) 条 · 115 产物 \(progress.completed)/\(progress.total) · 待刮削 \(progress.importedPendingCount)"
                } else {
                    countText = "已入库 \(progress.importedCount) 条 · 已有产物 \(progress.importedReadyCount) 条 · 待刮削 \(progress.importedPendingCount)"
                }
            } else if isScanMode {
                countText = "已发现 \(progress.scanFound) 条 · 先点「入库」写入媒体库"
            } else {
                countText = "已完成 \(progress.completed) / 总数 \(progress.total) · 失败 \(progress.failed)"
            }
        } else {
            countText = isScanMode ? "已处理 0 / 总数 0" : "已完成 0 / 总数 0 · 失败 0"
        }
        let junkSuffix = progress.scanJunkCompleted && scanOperation ? " · 垃圾候选 \(progress.scanJunkCandidates)" : ""
        let displayCountText = countText + junkSuffix
        let fraction: Double
        let totalDirs = max(progress.scanTotal, progress.scanDiscoveredDirectories, progress.scanQueuedDirectories, progress.scanDirectories)
        if (running || paused) && importOperation && progress.total > 0 {
            fraction = min(1.0, max(0.0, Double(progress.completed) / Double(max(1, progress.total))))
        } else if (running || paused) && scanOperation && !importOperation && totalDirs > 0 {
            fraction = min(1.0, max(0.0, Double(progress.scanDirectories) / Double(totalDirs)))
        } else if (running || paused) && !scanOperation && progress.total > 0 {
            fraction = min(1.0, max(0.0, Double(progress.completed) / Double(max(1, progress.total))))
        } else if showingResult && isScanMode {
            fraction = 1.0
        } else if showingResult && progress.total > 0 {
            fraction = min(1.0, max(0.0, Double(progress.completed) / Double(max(1, progress.total))))
        } else {
            fraction = 0.0
        }
        let elapsed = (running || showingResult || paused) ? progress.elapsed : 0
        let elapsedText = String(format: "用时 %02d:%02d", Int(elapsed) / 60, Int(elapsed) % 60)
        // 进度卡严格走系统组件：GlassCard（iOS 26 glassEffect / 旧版系统材质）+ 原生 ProgressView + 玻璃胶囊按钮。
        // 不自绘圆角底色、不自绘 Capsule 进度条；扫描期间主线程负担已由进度合并发布、暂停后台 WebView、
        // 暂停动态背景/离屏 Hero 动画承担，不牺牲原生液态玻璃视觉。
        return GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.sm) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(Brand.accentText)
                    .animation(Motion.control, value: fraction)
                    .accessibilityLabel("任务进度")
                HStack {
                    Text(displayCountText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(TextColor.secondary)
                        .lineLimit(1)
                    Spacer(minLength: Space.xs)
                    Text(elapsedText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(TextColor.secondary)
                }
                if (running || paused) && scanOperation && !importOperation && !progress.scanCurrent.isEmpty {
                    Text(progress.scanCurrent)
                        .font(.caption2)
                        .foregroundStyle(TextColor.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let syncText = uploadSummaryText {
                    Text(syncText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(TextColor.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: Space.xs) {
                    Button {
                        panelVisible = true
                        if paused && importOperation {
                            pipeline.startImport()
                        } else if isScanMode {
                            pipeline.startScanOnly()
                        } else {
                            pipeline.startScrapeOnly()
                        }
                    } label: {
                        Text(paused ? "继续" : "开始")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .modifier(PeachGlassPillModifier())
                    }
                    .buttonStyle(.momRowPress)
                    .disabled(running)
                    .opacity(running ? 0.45 : 1)
                    .accessibilityLabel(paused
                        ? (importOperation ? "继续入库读取 115 产物" : (scanOperation ? "继续扫描与入库" : "继续刮削与同步"))
                        : (isScanMode ? "开始扫描与入库" : "开始刮削与同步"))

                    Button {
                        pipeline.cancel()
                    } label: {
                        Text("停止")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .modifier(PeachGlassPillModifier())
                    }
                    .buttonStyle(.momRowPress)
                    .disabled(!running)
                    .opacity(running ? 1 : 0.45)
                    .accessibilityLabel("停止当前任务")
                }
            }
        }
    }
}

public struct PeachTaskRowsCard: View {
    @Binding var isScanMode: Bool
    @Binding var panelVisible: Bool
    @Namespace private var zoomNamespace

    public init(isScanMode: Binding<Bool>, panelVisible: Binding<Bool>) {
        self._isScanMode = isScanMode
        self._panelVisible = panelVisible
    }

    public var body: some View {
        taskRowsCard
    }

    private var taskRowsCard: some View {
        // 一张连续的玻璃卡片：玻璃只作为独立背景层（GlassCardGroup），行内容不处于 glassEffect 子树内。
        // 这样 zoom 源的几何就是被点击的单行自身，而不会被液态玻璃容器合并成整张卡片。
        GlassCardGroup(radius: Radius.card, padding: 0) {
            VStack(spacing: 0) {
                PeachTaskSwipeActionsList(
                    isScanMode: $isScanMode,
                    panelVisible: $panelVisible
                )
                .frame(height: 186)

                taskDivider

                taskLink(
                    id: "peach-task-unscraped",
                    title: "未刮削",
                    symbol: "tray.and.arrow.down.fill",
                    tone: .orange,
                    destination: { PeachUnscrapedScreen() },
                    subtitle: { PeachTaskCountSubtitle(kind: .unscraped) }
                )

                taskDivider

                taskLink(
                    id: "peach-task-recognition",
                    title: "识图记录",
                    symbol: "viewfinder",
                    tone: .teal,
                    destination: { PeachRecognitionRecordsScreen() },
                    subtitle: { Text("查看快闪识图结果并回链同一结果详情") }
                )

                taskDivider

                taskLink(
                    id: "peach-task-library",
                    title: "馆藏作品",
                    symbol: "heart.fill",
                    tone: .pink,
                    destination: { PeachFilteredLibraryScreen(filter: .scraped) },
                    subtitle: { PeachTaskCountSubtitle(kind: .scraped) }
                )

                taskDivider

                taskLink(
                    id: "peach-task-downloads",
                    title: "下载与磁力",
                    symbol: "arrow.down.to.line",
                    tone: .blue,
                    destination: { PeachDownloadsHubView() },
                    subtitle: { EmptyView() }
                )

                taskDivider

                taskLink(
                    id: "peach-task-duplicates",
                    title: "影片去重",
                    symbol: "folder.fill",
                    tone: .indigo,
                    destination: { PeachDuplicateView() },
                    subtitle: { Text("按番号查找并删除重复影片") }
                )
            }
        }
    }

    private var taskDivider: some View {
        Rectangle()
            .fill(LineColor.hairline)
            .frame(height: 1)
            .padding(.leading, Space.md + MOMRowMetrics.iconSize + Space.sm)
    }

    private func taskLink<Destination: View, Subtitle: View>(
        id: String,
        title: String,
        symbol: String,
        tone: MOMRowIconTone,
        @ViewBuilder destination: () -> Destination,
        @ViewBuilder subtitle: () -> Subtitle
    ) -> some View {
        NavigationLink {
            destination()
                .momZoomDestination(id: id, in: zoomNamespace)
        } label: {
            taskRow(
                title: title,
                symbol: symbol,
                tone: tone,
                showsChevron: true,
                subtitle: subtitle
            )
            .contentShape(Rectangle())
            .momZoomSource(id: id, in: zoomNamespace, cornerRadius: ZoomCorner.card)
        }
        .buttonStyle(.momRowPress)
    }

    private func taskRow<Subtitle: View>(title: String, symbol: String, tone: MOMRowIconTone, showsChevron: Bool, @ViewBuilder subtitle: () -> Subtitle) -> some View {
        HStack(alignment: .center, spacing: Space.sm) {
            MOMRowIcon(symbol: symbol, tone: tone)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                subtitle()
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, Space.md)
        .frame(minHeight: MOMRowMetrics.taskRowHeight, alignment: .center)
    }
}

/// 扫描与入库 / 刮削与同步 / STRM 索引三行：只有放进 List 才能拿到 iOS 原生 swipeActions。
/// 行尾（trailing edge）右滑显示 扫描 / 入库 / 刮削 / 同步 / 生成 / 上传；点按钮才显示对应功能卡。
private struct PeachTaskSwipeActionsList: View {
    @Binding var isScanMode: Bool
    @Binding var panelVisible: Bool
    @StateObject private var pipeline = PeachPipelineService.shared
    @StateObject private var strmIndex = PeachSTRMIndexService.shared
    @StateObject private var inbox = PeachScanInboxStore.shared
    @StateObject private var library = PeachLibraryStore.shared
    @State private var showSTRMIndexPanel = false

    private var canImport: Bool {
        inbox.count > 0 || !library.hydrationItems.isEmpty
    }

    init(isScanMode: Binding<Bool>, panelVisible: Binding<Bool>) {
        self._isScanMode = isScanMode
        self._panelVisible = panelVisible
    }

    var body: some View {
        List {
            scanRow
            scrapeRow
            strmIndexRow
        }
        .listStyle(.plain)
        .modifier(PeachTransparentListBackground())
        .environment(\.defaultMinListRowHeight, 0)
        .sheet(isPresented: $showSTRMIndexPanel) {
            PeachSTRMIndexPanel()
        }
    }

    private var scanRow: some View {
        PeachTaskSwipeRowLabel(
            title: "扫描与入库",
            symbol: "folder.badge.plus",
            subtitle: { PeachScanInboxSubtitleLine() }
        )
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                openScan()
            } label: {
                Text("扫描")
                    .font(.subheadline.weight(.semibold))
            }
            .tint(Color(light: 0x0A66D6, dark: 0x0A84FF))

            Button {
                openImport()
            } label: {
                Text("入库")
                    .font(.subheadline.weight(.semibold))
            }
            .tint(Color(light: 0x1F7A34, dark: 0x248A3D))
            .disabled(!canImport)
            .opacity(canImport ? 1 : 0.45)
            .accessibilityHint(canImport ? "把扫描暂存写入媒体库" : "扫描结果中没有符合入库条件的条目")
        }
    }

    private var scrapeRow: some View {
        PeachTaskSwipeRowLabel(
            title: "刮削与同步",
            symbol: "sparkles",
            subtitle: { PeachScrapeQueueSubtitleLine() }
        )
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                openScrape()
            } label: {
                Text("刮削")
                    .font(.subheadline.weight(.semibold))
            }
            .tint(Brand.accentText)

            Button {
                openSync()
            } label: {
                Text("同步")
                    .font(.subheadline.weight(.semibold))
            }
            .tint(Color(light: 0x3D3BC7, dark: 0x5E5CE6))
        }
    }

    private var strmIndexRow: some View {
        PeachTaskSwipeRowLabel(
            title: "STRM 索引",
            symbol: "doc.text.fill",
            subtitle: { PeachSTRMIndexSubtitleLine() }
        )
        .onTapGesture { showSTRMIndexPanel = true }
        .accessibilityAddTraits(.isButton)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                strmIndex.startGenerate()
            } label: {
                Text("生成")
                    .font(.subheadline.weight(.semibold))
            }
            .tint(Color(light: 0x1F7A34, dark: 0x248A3D))

            Button {
                strmIndex.startUpload()
            } label: {
                Text("上传")
                    .font(.subheadline.weight(.semibold))
            }
            .tint(Color(light: 0x0A66D6, dark: 0x0A84FF))
        }
    }

    private func openScan() {
        isScanMode = true
        panelVisible = true
        pipeline.startScan()
    }

    private func openImport() {
        guard canImport else { return }
        isScanMode = true
        panelVisible = true
        pipeline.startImport()
    }

    private func openScrape() {
        isScanMode = false
        panelVisible = true
        pipeline.startScrapeOnly()
    }

    private func openSync() {
        isScanMode = false
        panelVisible = true
        pipeline.startSync()
    }
}

private struct PeachTaskSwipeRowLabel<Subtitle: View>: View {
    let title: String
    let symbol: String
    let subtitle: Subtitle

    init(title: String, symbol: String, @ViewBuilder subtitle: () -> Subtitle) {
        self.title = title
        self.symbol = symbol
        self.subtitle = subtitle()
    }

    var body: some View {
        HStack(alignment: .center, spacing: Space.sm) {
            MOMRowIcon(symbol: symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                subtitle
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.md)
        .frame(maxWidth: .infinity, minHeight: MOMRowMetrics.taskRowHeight, alignment: .center)
        .contentShape(Rectangle())
    }
}

/// 扫描入库行副标题：只观察扫描暂存与媒体库，避免上传队列进度高频刷新带动整张卡重排。
private struct PeachScanInboxSubtitleLine: View {
    @StateObject private var inbox = PeachScanInboxStore.shared
    @StateObject private var library = PeachLibraryStore.shared

    var body: some View {
        Group {
            if inbox.count > 0 {
                Text("扫描暂存 \(inbox.count) 条待入库 · \(inbox.readyCount) 条已有产物直接入库并读取 115 产物")
            } else {
                Text("未刮削 \(library.unscrapedItems.count) 条 · 已入库 \(library.importedItems.count) 条 · 待读 115 产物 \(library.hydrationItems.count) 条")
            }
        }
    }
}

/// 刮削同步行副标题：待刮削/待水化条数 + 115 同步队列计数。
private struct PeachScrapeQueueSubtitleLine: View {
    @StateObject private var library = PeachLibraryStore.shared
    @StateObject private var uploads = Peach115UploadCoordinator.shared

    var body: some View {
        let pendingScrape = library.unscrapedItems.count
        Text("待刮削 \(pendingScrape) 条（在线源）· 待读 115 产物 \(library.hydrationItems.count) 条 · 同步 待传 \(uploads.pendingCount) / 失败 \(uploads.failedCount)")
    }
}

/// STRM 索引行副标题：只显示真实计数，未生成时全部为 0。
private struct PeachSTRMIndexSubtitleLine: View {
    @StateObject private var service = PeachSTRMIndexService.shared

    var body: some View {
        Text("已回写 \(service.state.writtenBack) · 已生成 \(service.state.generated) · 待上传 \(service.state.pendingUpload) · 失败 \(service.state.failed)")
    }
}

/// 任务中心 STRM 索引面板：生成 / 上传 / 生成并上传 / 重建映射 / 全量水化，全部是独立动作。
private struct PeachSTRMIndexPanel: View {
    @StateObject private var service = PeachSTRMIndexService.shared
    @StateObject private var settings = PeachSettingsStore.shared
    @StateObject private var pipeline = PeachPipelineService.shared
    @StateObject private var inbox = PeachScanInboxStore.shared
    @StateObject private var library = PeachLibraryStore.shared
    @Environment(\.dismiss) private var dismiss

    private var canImport: Bool {
        inbox.count > 0 || !library.hydrationItems.isEmpty
    }

    var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    HStack {
                        Text("STRM 索引").font(.title3.weight(.bold)).foregroundStyle(.primary)
                        Spacer()
                        Button("完成") { dismiss() }.buttonStyle(.bordered)
                    }
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("仅索引 · 不提供播放").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            Text("只把映射单平铺到 115 /MOM_STRM；NFO、封面、剧照继续留在同步后的原视频目录，播放仍走现有 115 原视频链路。")
                                .font(.caption).foregroundStyle(TextColor.secondary)
                            Text("已回写 \(service.state.writtenBack) · 已生成 \(service.state.generated) · 待上传 \(service.state.pendingUpload) · 失败 \(service.state.failed)")
                                .font(.subheadline.weight(.medium).monospacedDigit()).foregroundStyle(.primary)
                            Text("目标目录：/MOM_STRM")
                                .font(.caption).foregroundStyle(TextColor.secondary)
                            if service.state.running {
                                ProgressView(value: service.state.total > 0 ? min(1, Double(service.state.completed) / Double(service.state.total)) : 0)
                                Text("\(service.state.operation)中… \(service.state.completed)/\(service.state.total)")
                                    .font(.caption).foregroundStyle(TextColor.secondary)
                            }
                            Text(service.state.message)
                                .font(.caption).foregroundStyle(TextColor.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.sm) {
                            HStack(spacing: Space.sm) {
                                actionButton("生成", primary: true) { service.startGenerate() }
                                actionButton("上传", primary: false) { service.startUpload() }
                            }
                            HStack(spacing: Space.sm) {
                                actionButton("生成并上传", primary: false) { service.startGenerateAndUpload() }
                                actionButton("重建映射", primary: false) { service.startGenerate() }
                            }
                            actionButton("扫描并读取 STRM", primary: false) {
                                pipeline.startScanOnly()
                            }
                            .disabled(service.state.running || pipeline.isRunning)
                            actionButton("读取 115 产物（入库）", primary: false) {
                                guard canImport else { return }
                                pipeline.startImport()
                            }
                            .disabled(service.state.running || pipeline.isRunning || !canImport)
                            .opacity(canImport ? 1 : 0.45)
                            Toggle("为未刮削/产物不齐条目生成 complete=0", isOn: Binding(
                                get: { settings.config.strmIncludeIncomplete },
                                set: { value in settings.update { $0.strmIncludeIncomplete = value } }
                            ))
                            .font(.caption)
                            Text("「同步」动作不会自动生成或上传 STRM；需在这里单独点「生成」「上传」或「生成并上传」。只扫描已挂载目录；需要读取 /MOM_STRM 请在挂载设置中显式挂载 MOM_STRM 目录。封面/剧照在线直读 115，不落盘。")
                                .font(.caption2).foregroundStyle(TextColor.secondary)
                        }
                    }
                    if pipeline.isRunning {
                        GlassCard(radius: Radius.card, padding: Space.md) {
                            VStack(alignment: .leading, spacing: Space.xs) {
                                Text("入库读取 / 刮削进度").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                Text(pipeline.progress.message.isEmpty ? "处理中… \(pipeline.progress.completed)/\(pipeline.progress.total)" : pipeline.progress.message)
                                    .font(.caption).foregroundStyle(TextColor.secondary)
                                ProgressView(value: pipeline.progress.total > 0 ? min(1, Double(pipeline.progress.completed) / Double(pipeline.progress.total)) : 0)
                            }
                        }
                    }
                }
                .padding(Space.margin)
            }
        }
    }

    @ViewBuilder
    private func actionButton(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        if primary {
            Button(action: action) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.borderedProminent)
            .disabled(service.state.running)
        } else {
            Button(action: action) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.bordered)
            .disabled(service.state.running)
        }
    }
}

/// iOS 16+ 去掉 List 自带底色；iOS 15 用 UITableView 外观兜底，不引入自绘渐变。
private struct PeachTransparentListBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollContentBackground(.hidden).background(Color.clear)
        } else {
            content.background(Color.clear)
        }
    }
}

/// 只让两行计数文字观察媒体库：扫描入库时媒体库每批发布，不再带着整张任务入口卡和导航转场一起重排。
private struct PeachTaskCountSubtitle: View {
    enum Kind {
        case unscraped
        case scraped
    }

    @StateObject private var library = PeachLibraryStore.shared
    let kind: Kind

    var body: some View {
        switch kind {
        case .unscraped:
            Text("\(library.unscrapedItems.count) 条待处理 · 手动搜索与一键重新刮削")
        case .scraped:
            Text("\(library.favoriteItems.count) 部已喜欢收藏")
        }
    }
}

// MARK: - 5.1 风格文件源页（本地媒体 + 多 115 网盘 + 挂载文件夹）

public struct PeachFileSourceView: View {
    @StateObject private var store = Peach115AccountStore.shared
    @StateObject private var pikpakStore = PikPakAccountStore.shared
    @StateObject private var library = PeachLibraryStore.shared
    @StateObject private var settings = PeachSettingsStore.shared
    @State private var showLogin = false
    @State private var loginTargetAccountID = ""
    @State private var showPikPakLogin = false
    @State private var pikPakLoginTargetAccountID = ""
    @State private var showPikPakFileManager = false
    @State private var pikPakManagerAccountID = ""
    @State private var loginOutcome: Peach115LoginOutcome = .mount
    @State private var showLocalImporter = false
    @State private var showDirectoryPicker = false
    @State private var directoryPickerTitle = "选择挂载文件夹"
    @State private var pickerAccountID = ""
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showAlert = false

    public init() {}

    private var localItems: [PeachLibraryItem] {
        library.items.filter { $0.record.source == .local }
    }

    private var hasLocalMedia: Bool {
        !localItems.isEmpty
    }

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    if hasLocalMedia {
                        localSection
                    }
                    ForEach(store.accounts) { account in
                        accountSection(account)
                    }
                    ForEach(pikpakStore.accounts) { account in
                        pikPakAccountSection(account)
                    }
                    if !hasLocalMedia && store.accounts.isEmpty && pikpakStore.accounts.isEmpty {
                        GlassCard(radius: Radius.card, padding: Space.lg) {
                            VStack(alignment: .leading, spacing: Space.xs) {
                                Text("尚未添加文件源")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text("点右上角 + 登录 115 或 PikPak 网盘，或从「本地媒体」导入设备内视频。")
                                    .font(.subheadline)
                                    .foregroundStyle(TextColor.secondary)
                            }
                        }
                    }
                    Text("扫描任务会遍历全部已挂载文件夹；本地媒体导入后需到「设置 > 媒体任务」完成扫描与刮削。")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                        .padding(.horizontal, Space.xs)
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
            }
        }
        .navigationTitle("文件源")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        presentLogin(targetAccountID: "")
                    } label: {
                        Label(store.accounts.isEmpty ? "115 网盘" : "登录另一个 115 网盘", systemImage: "externaldrive.connected.to.line.below")
                    }
                    Button {
                        presentPikPakLogin(targetAccountID: "")
                    } label: {
                        Label(pikpakStore.loggedInAccounts.isEmpty ? "PikPak 网盘" : "登录另一个 PikPak 网盘", systemImage: "externaldrive.badge.icloud")
                    }
                    Button {
                        showLocalImporter = true
                    } label: {
                        Label("本地媒体", systemImage: "folder")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新增文件源")
            }
        }
        .sheet(isPresented: $showLogin, onDismiss: { loginTargetAccountID = "" }) {
            PeachNavigationContainer {
                Peach115LoginView(targetAccountID: loginTargetAccountID, outcome: loginOutcome, showsCloseButton: true, onComplete: {
                    showLogin = false
                })
            }
            .interactiveDismissDisabled(false)
        }
        .sheet(isPresented: $showDirectoryPicker) {
            PeachNavigationContainer {
                Peach115DirectoryPickerView(accountID: pickerAccountID, title: directoryPickerTitle, onRelogin: {
                    showDirectoryPicker = false
                    presentLogin(targetAccountID: pickerAccountID)
                }) { cid, name, path in
                    store.addMount(accountID: pickerAccountID, directoryID: cid, name: name, path: path)
                    showDirectoryPicker = false
                }
            }
        }
        .sheet(isPresented: $showPikPakLogin, onDismiss: { pikPakLoginTargetAccountID = "" }) {
            PeachNavigationContainer {
                PikPakLoginView(targetAccountID: pikPakLoginTargetAccountID, showsCloseButton: true, onComplete: {
                    showPikPakLogin = false
                })
            }
            .interactiveDismissDisabled(false)
        }
        .sheet(isPresented: $showPikPakFileManager) {
            PeachNavigationContainer {
                PikPakFileManagerView(accountID: pikPakManagerAccountID, showsCloseButton: true)
            }
        }
        .fileImporter(
            isPresented: $showLocalImporter,
            allowedContentTypes: [UTType.audiovisualContent],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    importLocalMedia(url)
                }
            case .failure(let error):
                showAlert(title: "未导入", message: error.localizedDescription)
            }
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button("知道了") {}
        } message: {
            Text(alertMessage)
        }
    }

    private func presentLogin(targetAccountID: String) {
        loginTargetAccountID = targetAccountID
        loginOutcome = .mount
        showLogin = true
    }

    private func presentPikPakLogin(targetAccountID: String) {
        pikPakLoginTargetAccountID = targetAccountID
        showPikPakLogin = true
    }

    private func pikPakAccountSection(_ account: PikPakAccount) -> some View {
        let hasSession = pikpakStore.session(for: account.id) != nil
        let active = pikpakStore.activeAccountID == account.id && hasSession
        return VStack(alignment: .leading, spacing: Space.xs) {
            sectionHeader("PikPak 网盘 · \(account.displayName)")
            GlassCard(radius: Radius.card, padding: 0) {
                VStack(spacing: 0) {
                    Menu {
                        pikPakAccountMenu(account, hasSession: hasSession)
                    } label: {
                        HStack(spacing: Space.sm) {
                            MOMRowIcon(symbol: "externaldrive.badge.icloud", tone: .purple)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.displayName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("\(hasSession ? "已登录" : "登录已失效") · \(account.maskedAccount) · 点击管理")
                                    .font(.caption)
                                    .foregroundStyle(TextColor.secondary)
                            }
                            Spacer(minLength: 0)
                            if active {
                                Image(systemName: "checkmark")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Brand.accentText)
                            }
                        }
                        .padding(.horizontal, Space.md)
                        .momCardRow()
                        .contentShape(Rectangle())
                    }
                    Divider().padding(.leading, 58)
                    Button {
                        pikPakManagerAccountID = account.id
                        showPikPakFileManager = true
                    } label: {
                        HStack(spacing: Space.sm) {
                            MOMRowIcon(symbol: "folder.fill", tone: .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("文件管理")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text("浏览、搜索、新建文件夹、重命名、删除与播放")
                                    .font(.caption)
                                    .foregroundStyle(TextColor.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(TextColor.secondary)
                        }
                        .padding(.horizontal, Space.md)
                        .momCardRow()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.momRowPress)
                }
            }
        }
    }

    @ViewBuilder
    private func pikPakAccountMenu(_ account: PikPakAccount, hasSession: Bool) -> some View {
        Button {
            pikPakManagerAccountID = account.id
            showPikPakFileManager = true
        } label: {
            Label("文件管理", systemImage: "folder")
        }
        if pikpakStore.activeAccountID != account.id {
            Button {
                pikpakStore.activeAccountID = account.id
            } label: {
                Label("设为当前网盘", systemImage: "checkmark.circle")
            }
        }
        Button {
            presentPikPakLogin(targetAccountID: account.id)
        } label: {
            Label(hasSession ? "重新登录 / 更新凭证" : "重新登录", systemImage: "arrow.triangle.2.circlepath")
        }
        if hasSession {
            Button(role: .destructive) {
                pikpakStore.logout(accountID: account.id, removeAccount: false)
            } label: {
                Label("退出登录（保留账号）", systemImage: "rectangle.portrait.and.arrow.right")
            }
        }
        Button(role: .destructive) {
            pikpakStore.removeAccount(account.id)
        } label: {
            Label("移除此网盘", systemImage: "trash")
        }
    }

    private var localSection: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            sectionHeader("本地媒体")
            GlassCard(radius: Radius.card, padding: 0) {
                Button {
                    settings.update { $0.fileSource = "local" }
                } label: {
                    HStack(spacing: Space.sm) {
                        MOMRowIcon(symbol: "internaldrive.fill", tone: .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("本地媒体")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(settings.config.fileSource == "local"
                                 ? "当前文件源 · 设备内媒体文件"
                                 : "设备内媒体文件 · \(localItems.count) 个视频")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                        }
                        Spacer(minLength: 0)
                        if settings.config.fileSource == "local" {
                            Image(systemName: "checkmark")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Brand.accentText)
                        }
                    }
                    .padding(.horizontal, Space.md)
                    .momCardRow()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.momRowPress)
            }
        }
    }

    private func accountSection(_ account: Peach115Account) -> some View {
        let accountMounts = store.mounts(for: account.id)
        let active = store.activeAccountID == account.id
        return VStack(alignment: .leading, spacing: Space.xs) {
            sectionHeader("115 网盘 · \(account.nickname)")
            GlassCard(radius: Radius.card, padding: 0) {
                VStack(spacing: 0) {
                    Menu {
                        accountMenu(account, mounts: accountMounts)
                    } label: {
                        HStack(spacing: Space.sm) {
                            MOMRowIcon(symbol: "cloud.fill", tone: .cyan)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.nickname.isEmpty ? "已登录账号" : account.nickname)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("\(accountMounts.count) 个挂载文件夹 · \(active ? "当前网盘" : "非当前网盘") · 点击管理")
                                    .font(.caption)
                                    .foregroundStyle(TextColor.secondary)
                            }
                            Spacer(minLength: 0)
                            if active {
                                Image(systemName: "checkmark")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Brand.accentText)
                            }
                        }
                        .padding(.horizontal, Space.md)
                        .momCardRow()
                        .contentShape(Rectangle())
                    }
                    ForEach(accountMounts) { mount in
                        Divider().padding(.leading, 58)
                        Menu {
                            mountMenu(mount, account: account)
                        } label: {
                            HStack(spacing: Space.sm) {
                                MOMRowIcon(symbol: "folder.fill", tone: .orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mount.name.isEmpty ? "未命名文件夹" : mount.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(mountSubtitle(mount))
                                        .font(.caption)
                                        .foregroundStyle(TextColor.secondary)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(TextColor.secondary)
                            }
                            .padding(.horizontal, Space.md)
                            .momCardRow()
                            .contentShape(Rectangle())
                        }
                    }
                    if accountMounts.isEmpty {
                        Divider().padding(.leading, 58)
                        HStack(spacing: Space.sm) {
                            MOMRowIcon(symbol: "folder", tone: .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("尚未挂载文件夹")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text("点上方网盘行，选择「选择挂载文件夹」开始添加")
                                    .font(.caption)
                                    .foregroundStyle(TextColor.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Space.md)
                        .momCardRow()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func accountMenu(_ account: Peach115Account, mounts: [Peach115Mount]) -> some View {
        Button {
            pickerAccountID = account.id
            directoryPickerTitle = "选择挂载文件夹"
            showDirectoryPicker = true
        } label: {
            Label(mounts.isEmpty ? "选择挂载文件夹" : "挂载多个文件夹", systemImage: "folder.badge.plus")
        }
        Button {
            pickerAccountID = account.id
            directoryPickerTitle = "115 文件管理"
            showDirectoryPicker = true
        } label: {
            Label("文件管理", systemImage: "folder")
        }
        if store.activeAccountID != account.id {
            Button {
                store.activeAccountID = account.id
            } label: {
                Label("设为当前网盘", systemImage: "checkmark.circle")
            }
        }
        Button {
            presentLogin(targetAccountID: account.id)
        } label: {
            Label("重新登录此网盘", systemImage: "arrow.triangle.2.circlepath")
        }
        if !mounts.isEmpty {
            Menu {
                ForEach(mounts) { mount in
                    Button(role: .destructive) {
                        store.removeMount(mount)
                    } label: {
                        Label("取消挂载：\(mount.name.isEmpty ? mount.directoryID : mount.name)", systemImage: "folder.badge.minus")
                    }
                }
            } label: {
                Label("管理已挂载文件夹", systemImage: "folder")
            }
        }
        Button(role: .destructive) {
            store.removeAccount(account.id)
        } label: {
            Label("移除此网盘", systemImage: "trash")
        }
    }

    @ViewBuilder
    private func mountMenu(_ mount: Peach115Mount, account: Peach115Account) -> some View {
        if store.activeAccountID != account.id {
            Button {
                store.activeAccountID = account.id
            } label: {
                Label("设为当前网盘", systemImage: "checkmark.circle")
            }
        }
        Button {
            pickerAccountID = account.id
            showDirectoryPicker = true
        } label: {
            Label("再挂载一个文件夹", systemImage: "folder.badge.plus")
        }
        Button(role: .destructive) {
            store.removeMount(mount)
        } label: {
            Label("取消挂载此文件夹", systemImage: "folder.badge.minus")
        }
    }

    private func mountSubtitle(_ mount: Peach115Mount) -> String {
        let rawID = mount.directoryID
        let shortID = rawID.count > 8 ? String(rawID.prefix(8)) + "…" : rawID
        let path = mount.path.isEmpty ? "115 网盘" : mount.path
        return "\(path) · 目录 \(shortID)"
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(TextColor.secondary)
            .padding(.horizontal, Space.xs)
            .textCase(nil)
    }

    private func showAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
        showAlert = true
    }

    private func importLocalMedia(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        let bytes = UInt64(max(0, values?.fileSize ?? 0))
        let ext = url.pathExtension.lowercased()
        let config = settings.snapshot()
        let isRegular = values?.isRegularFile ?? true
        guard isRegular, config.videoExtensions.contains(ext), bytes > 0, bytes >= config.minimumFileBytes else {
            showAlert(title: "未导入", message: "请选择受支持、非空且大小足够的普通视频文件。")
            return
        }
        let files = FileManager.default
        let directory = PeachPaths.supportRoot.appendingPathComponent("LocalMedia", isDirectory: true)
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            let name = url.lastPathComponent.isEmpty ? "本地视频" : url.lastPathComponent
            var target = directory.appendingPathComponent(name)
            if files.fileExists(atPath: target.path) {
                let stem = (name as NSString).deletingPathExtension
                let suffix = String(UUID().uuidString.prefix(8))
                target = directory.appendingPathComponent("\(stem)-\(suffix).\(ext)")
            }
            try files.copyItem(at: url, to: target)
            let record = PeachMediaRecord(
                id: PeachMediaRecord.stableIdentifier(path: target.path, source: .local),
                source: .local,
                path: target.path,
                name: name,
                fileExtension: ext,
                bytes: bytes,
                directoryIdentifier: directory.path,
                remoteIdentifier: "",
                remotePickCode: "",
                accountID: ""
            )
            PeachLibraryStore.shared.upsert(record: record, status: .unscraped)
            settings.update { $0.fileSource = "local" }
            showAlert(title: "本地媒体已添加", message: "已导入“\(name)”。请到任务中心完成扫描与刮削后播放。")
        } catch {
            showAlert(title: "导入失败", message: error.localizedDescription)
        }
    }
}

// MARK: - 115 目录浏览器（挂载文件夹选择）

struct Peach115DirectoryPickerView: View {
    private struct Node: Hashable {
        var cid: String
        var name: String
        var path: String
    }

    let accountID: String
    let onPick: (String, String, String) -> Void
    private let pickerTitle: String
    private let actionTitle: String
    private let showsCloseButton: Bool
    private let onRelogin: (() -> Void)?

    init(accountID: String, title: String = "选择挂载文件夹", actionTitle: String = "挂载当前目录", showsCloseButton: Bool = true, onRelogin: (() -> Void)? = nil, onPick: @escaping (String, String, String) -> Void) {
        self.accountID = accountID
        self.onPick = onPick
        self.pickerTitle = title
        self.actionTitle = actionTitle
        self.showsCloseButton = showsCloseButton
        self.onRelogin = onRelogin
    }

    @Environment(\.dismiss) private var dismiss
    @State private var stack: [Node] = [Node(cid: "0", name: "115 根目录", path: "/")]
    @State private var entries: [Peach115Entry] = []
    @State private var totalCount = 0
    @State private var loadedCount = 0
    @State private var loading = false
    @State private var loadingMore = false
    @State private var errorText = ""
    @State private var authExpired = false
    @State private var generation = 0
    @State private var loadTask: Task<Void, Never>?
    @State private var query = ""
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var renameTarget: Peach115Entry?
    @State private var renameName = ""
    @State private var deleteTarget: Peach115Entry?
    @State private var actionMessage = ""
    @State private var mutating = false

    private var current: Node {
        stack.last ?? Node(cid: "0", name: "115 根目录", path: "/")
    }

    private var filteredEntries: [Peach115Entry] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched = keyword.isEmpty ? entries : entries.filter { $0.name.localizedCaseInsensitiveContains(keyword) }
        return matched.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private var folders: [Peach115Entry] {
        filteredEntries.filter { $0.isDirectory }
    }

    private var files: [Peach115Entry] {
        filteredEntries.filter { !$0.isDirectory }
    }

    var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(current.name)
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("路径：\(current.path) · cid \(current.cid)")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                            if totalCount > 0 || loadedCount > 0 {
                                Text("已读取 \(loadedCount)/\(max(totalCount, loadedCount)) 项 · 文件夹 \(entries.filter(\.isDirectory).count) 个 · 文件 \(entries.filter { !$0.isDirectory }.count) 个")
                                    .font(.caption2)
                                    .foregroundStyle(TextColor.secondary)
                            }
                            Button(actionTitle) {
                                cancelLoad()
                                let name = current.cid == "0" ? "115 根目录" : current.name
                                onPick(current.cid, name.isEmpty ? "115 目录 \(current.cid)" : name, current.path)
                                dismiss()
                            }
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .modifier(PeachGlassPillModifier())
                            .buttonStyle(.momRowPress)
                            .padding(.top, Space.xs)
                        }
                    }

                    if loading && entries.isEmpty {
                        ProgressView("正在读取目录…")
                            .frame(maxWidth: .infinity)
                            .padding(Space.lg)
                    }

                    if !errorText.isEmpty {
                        GlassCard(radius: Radius.card, padding: Space.md) {
                            VStack(alignment: .leading, spacing: Space.xs) {
                                Text(errorText)
                                    .font(.subheadline)
                                    .foregroundStyle(TextColor.secondary)
                                HStack(spacing: Space.sm) {
                                    Button("重试") { loadCurrent(node: current) }
                                        .buttonStyle(.bordered)
                                    if authExpired, let onRelogin {
                                        Button("重新登录") {
                                            cancelLoad()
                                            onRelogin()
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(Brand.accentControl)
                                    }
                                }
                            }
                        }
                    }

                    if !folders.isEmpty {
                        GlassCard(radius: Radius.card, padding: 0) {
                            VStack(spacing: 0) {
                                ForEach(folders, id: \.id) { entry in
                                    Button {
                                        let cid = entry.entryID.isEmpty ? entry.id : entry.entryID
                                        let childPath = current.path == "/" ? "/\(entry.name)" : "\(current.path)/\(entry.name)"
                                        let child = Node(cid: cid, name: entry.name, path: childPath)
                                        stack.append(child)
                                        query = ""
                                        loadCurrent(node: child)
                                    } label: {
                                        HStack(spacing: Space.sm) {
                                            MOMRowIcon(symbol: "folder.fill", tone: .orange)
                                            Text(entry.name)
                                                .font(.subheadline)
                                                .foregroundStyle(.primary)
                                                .lineLimit(2)
                                            Spacer(minLength: 0)
                                            Image(systemName: "chevron.right")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(TextColor.secondary)
                                        }
                                        .padding(.horizontal, Space.md)
                                        .padding(.vertical, Space.sm)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.momRowPress)
                                    .contextMenu {
                                        Button {
                                            renameTarget = entry
                                            renameName = entry.name
                                        } label: { Label("重命名", systemImage: "pencil") }
                                        Button(role: .destructive) {
                                            deleteTarget = entry
                                        } label: { Label("删除", systemImage: "trash") }
                                    }
                                    if entry.id != folders.last?.id {
                                        Divider().padding(.leading, 56)
                                    }
                                }
                            }
                        }
                    }

                    if !files.isEmpty {
                        GlassCard(radius: Radius.card, padding: 0) {
                            VStack(spacing: 0) {
                                ForEach(files, id: \.id) { entry in
                                    HStack(spacing: Space.sm) {
                                        MOMRowIcon(symbol: "doc.fill", tone: .blue)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.name)
                                                .font(.subheadline)
                                                .foregroundStyle(.primary)
                                                .lineLimit(2)
                                            if entry.bytes > 0 {
                                                Text(ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .file))
                                                    .font(.caption2)
                                                    .foregroundStyle(TextColor.secondary)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, Space.md)
                                    .padding(.vertical, Space.sm)
                                    .contentShape(Rectangle())
                                    .contextMenu {
                                        Button {
                                            renameTarget = entry
                                            renameName = entry.name
                                        } label: { Label("重命名", systemImage: "pencil") }
                                        Button(role: .destructive) {
                                            deleteTarget = entry
                                        } label: { Label("删除", systemImage: "trash") }
                                    }
                                    if entry.id != files.last?.id {
                                        Divider().padding(.leading, 56)
                                    }
                                }
                            }
                        }
                    }

                    if !actionMessage.isEmpty {
                        Text(actionMessage)
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                    }

                    if loading && !entries.isEmpty {
                        HStack(spacing: Space.xs) {
                            ProgressView()
                            Text("正在加载更多… 已读取 \(loadedCount)/\(max(totalCount, loadedCount)) 项")
                                .font(.footnote)
                                .foregroundStyle(TextColor.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(Space.md)
                    }

                    if !loading, errorText.isEmpty, filteredEntries.isEmpty {
                        GlassCard(radius: Radius.card, padding: Space.lg) {
                            Text(query.isEmpty ? "当前目录为空，可直接点上方「\(actionTitle)」，或用右上角新建文件夹。" : "当前目录没有匹配「\(query)」的文件或文件夹")
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                        }
                    }
                }
                .padding(Space.margin)
            }
            .refreshable {
                loadCurrent(node: current)
            }
        }
        .navigationTitle(pickerTitle)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索当前目录文件/文件夹")
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if stack.count > 1 {
                    Button("上一级") {
                        stack.removeLast()
                        query = ""
                        loadCurrent(node: stack.last)
                    }
                } else if showsCloseButton {
                    Button("关闭") { cancelLoad(); dismiss() }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    newFolderName = ""
                    showNewFolder = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .disabled(mutating || loading)
                .accessibilityLabel("新建文件夹")
            }
        }
        .alert("新建文件夹", isPresented: $showNewFolder) {
            TextField("文件夹名称", text: $newFolderName)
            Button("取消", role: .cancel) {}
            Button("创建") { createFolder() }
        } message: {
            Text("将在「\(current.name)」内创建，115 目录写入受网盘频控保护。")
        }
        .alert("重命名", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("新名称", text: $renameName)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") { renameSelected() }
        }
        .alert("删除项目", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })) {
            Button("取消", role: .cancel) { deleteTarget = nil }
            Button("删除", role: .destructive) { deleteSelected() }
        } message: {
            Text("确认删除「\(deleteTarget?.name ?? "")」？115 删除接口会移入回收站，请谨慎操作。")
        }
        .onAppear {
            if entries.isEmpty && !loading && errorText.isEmpty {
                loadCurrent(node: current)
            }
        }
        .onDisappear {
            cancelLoad()
        }
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { actionMessage = "文件夹名称不能为空"; return }
        mutating = true
        Task {
            do {
                _ = try await Peach115Client.shared.createDirectory(name: name, parentID: current.cid, accountID: accountID)
                await MainActor.run {
                    mutating = false
                    showNewFolder = false
                    actionMessage = "已创建文件夹：\(name)"
                    loadCurrent(node: current)
                }
            } catch {
                await MainActor.run {
                    mutating = false
                    actionMessage = "新建失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func renameSelected() {
        guard let target = renameTarget else { return }
        let name = renameName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { actionMessage = "名称不能为空"; return }
        let itemID = target.entryID.isEmpty ? target.id : target.entryID
        mutating = true
        Task {
            do {
                try await Peach115Client.shared.renameItem(itemID: itemID, to: name, accountID: accountID)
                await MainActor.run {
                    mutating = false
                    renameTarget = nil
                    actionMessage = "已重命名为：\(name)"
                    loadCurrent(node: current)
                }
            } catch {
                await MainActor.run {
                    mutating = false
                    actionMessage = "重命名失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func deleteSelected() {
        guard let target = deleteTarget else { return }
        let itemID = target.entryID.isEmpty ? target.id : target.entryID
        mutating = true
        Task {
            do {
                try await Peach115Client.shared.deleteItems(itemIDs: [itemID], accountID: accountID)
                await MainActor.run {
                    mutating = false
                    deleteTarget = nil
                    actionMessage = "已删除：\(target.name)"
                    loadCurrent(node: current)
                }
            } catch {
                await MainActor.run {
                    mutating = false
                    deleteTarget = nil
                    actionMessage = "删除失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func cancelLoad() {
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        loading = false
        loadingMore = false
    }

    private func loadCurrent(node: Node? = nil) {
        loadTask?.cancel()
        generation += 1
        let target = node ?? current
        let runGeneration = generation
        entries = []
        totalCount = 0
        loadedCount = 0
        errorText = ""
        authExpired = false
        loading = true
        loadingMore = false
        let limit = min(1000, max(20, PeachSettingsStore.shared.snapshot().pageSize))
        loadTask = Task {
            do {
                var offset = 0
                var seen = Set<String>()
                var allFolders: [Peach115Entry] = []
                var knownTotal = 0
                while true {
                    try Task.checkCancellation()
                    let page = try await Peach115Client.shared.browseDirectory(
                        cid: target.cid,
                        offset: offset,
                        limit: limit,
                        accountID: accountID
                    )
                    try Task.checkCancellation()
                    let received = max(0, page.receivedCount)
                    for entry in page.entries {
                        let key = entry.id
                        if seen.insert(key).inserted { allFolders.append(entry) }
                    }
                    let total = max(page.totalCount, offset + received, knownTotal)
                    knownTotal = total
                    offset += received
                    let loadedSnapshot = offset
                    let entriesSnapshot = allFolders
                    await MainActor.run {
                        guard self.generation == runGeneration else { return }
                        self.entries = entriesSnapshot
                        self.loadedCount = loadedSnapshot
                        self.totalCount = total
                        self.loading = (offset < total)
                        self.loadingMore = (offset < total)
                    }
                    if received <= 0 || offset >= total { break }
                }
                await MainActor.run {
                    guard self.generation == runGeneration else { return }
                    self.loading = false
                    self.loadingMore = false
                    PeachLog("115 文件管理读取完成 cid=\(target.cid) 总计=\(knownTotal) 条目=\(allFolders.count) 文件夹=\(allFolders.filter(\.isDirectory).count) 文件=\(allFolders.filter { !$0.isDirectory }.count)")
                }
            } catch {
                if Task.isCancelled || (error as? PeachError)?.isCancellation == true { return }
                await MainActor.run {
                    guard self.generation == runGeneration else { return }
                    PeachLog("115 目录选择器读取失败 cid=\(target.cid) error=\(error.localizedDescription)")
                    self.errorText = "读取失败：\(error.localizedDescription)"
                    let peach = error as? PeachError
                    let authError = peach?.isAuth == true
                        || error.localizedDescription.contains("登录超时")
                        || error.localizedDescription.contains("请重新登录")
                        || error.localizedDescription.contains("Cookie 已失效")
                    self.authExpired = authError
                    self.loading = false
                    self.loadingMore = false
                }
            }
        }
    }
}

// MARK: - 5.1 风格「刮削与元数据」设置页（来源 / 规则 / 产物）

public struct PeachScrapeSettingsView: View {
    @StateObject private var settings = PeachSettingsStore.shared
    @StateObject private var pipeline = PeachPipelineService.shared
    @StateObject private var memory = PeachMemoryGovernor.shared
    @StateObject private var watchdog = PeachWatchdog.shared
    @State private var patternDraft: String = ""
    @State private var patternMessage: String = ""
    @State private var patternMessageIsError: Bool = false

    public init() {}

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    sectionHeader("来源")
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.sm) {
                            Text("扫描来源")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Picker("扫描来源", selection: Binding(
                                get: { settings.config.fileSource },
                                set: { value in settings.update { $0.fileSource = value } }
                            )) {
                                Text("全部").tag("all")
                                Text("仅本地").tag("local")
                                Text("仅 115").tag("cloud115")
                            }
                            .pickerStyle(.segmented)
                            TextField("本地扫描目录（留空=默认目录）", text: Binding(
                                get: { settings.config.localScanDirectory },
                                set: { value in settings.update { $0.localScanDirectory = value } }
                            ))
                            .textFieldStyle(.roundedBorder)
                            TextField("自定义刮削源 Base URL（留空=默认路线）", text: Binding(
                                get: { settings.config.customProviderBaseURL },
                                set: { value in settings.update { $0.customProviderBaseURL = value } }
                            ))
                            .textFieldStyle(.roundedBorder)
                            TextField("女优头像 URL 模板（可选）", text: Binding(
                                get: { settings.config.personAvatarURLTemplate },
                                set: { value in settings.update { $0.personAvatarURLTemplate = value } }
                            ))
                            .textFieldStyle(.roundedBorder)
                            Toggle("成人内容校验", isOn: Binding(
                                get: { settings.config.adultModeEnabled },
                                set: { value in settings.update { $0.adultModeEnabled = value } }
                            ))
                            Divider()
                            Text("作用：扫描来源控制这次扫描只走本地、只走 115 或两者都走；本地扫描目录留空时使用 App 默认目录；自定义刮削源 Base URL 用于覆盖在线刮削入口；女优头像模板用于拼接演员头像地址；成人内容校验会过滤掉不满足该配置的刮削结果。")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    sectionHeader("规则")
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Stepper("刮削并发上限：\(settings.config.maxConcurrent)", value: Binding(
                                get: { settings.config.maxConcurrent },
                                set: { value in settings.update { $0.maxConcurrent = min(16, max(1, value)) } }
                            ), in: 1...16)
                            Stepper("每页条数：\(settings.config.pageSize)", value: Binding(
                                get: { settings.config.pageSize },
                                set: { value in settings.update { $0.pageSize = min(1000, max(20, value)) } }
                            ), in: 20...1000, step: 50)
                            Stepper("每秒请求上限 QPS：\(String(format: "%.1f", settings.config.qps))", value: Binding(
                                get: { settings.config.qps },
                                set: { value in settings.update { $0.qps = min(10.0, max(0.1, value)) } }
                            ), in: 0.1...10.0, step: 0.1)
                            Stepper("每分钟请求上限 QPM：\(Int(settings.config.qpm))", value: Binding(
                                get: { settings.config.qpm },
                                set: { value in settings.update { $0.qpm = min(600.0, max(1.0, value)) } }
                            ), in: 1...600, step: 10)
                            Toggle("增量扫描（默认开启，间隔内只扫新增顶层文件夹）", isOn: Binding(
                                get: { settings.config.incrementalScanEnabled },
                                set: { value in settings.update { $0.incrementalScanEnabled = value } }
                            ))
                            Stepper("全量对账间隔：\(Int(settings.config.fullScanIntervalHours)) 小时", value: Binding(
                                get: { settings.config.fullScanIntervalHours },
                                set: { value in settings.update { $0.fullScanIntervalHours = min(72.0, max(24.0, value)) } }
                            ), in: 24...72, step: 24)
                            Button {
                                pipeline.startFullScanReconciliation()
                            } label: {
                                Label("立即全量对账一次", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .buttonStyle(NativeLiquidGlassButtonStyle(.regular))
                            .disabled(pipeline.isRunning)
                            Text("115 列目录默认按 90 次/分钟单路起步；连续成功后自动升到 120、150 次/分钟并最多 2 路在途（请求间隔带 ±10% 抖动）。一旦遇到 405/429/403 或人机验证会立即停止、保存断点并冷却 120 秒。\n增量扫描默认开启：成功扫描后持久化目录快照（含目录条目与产物 pickcode），下次只列根目录并扫描新增顶层文件夹，旧目录直接复用快照；全量对账默认 72 小时（可设 24 / 48 / 72 小时），也可点「立即全量对账一次」手动忽略快照重扫全部目录。\n入库与刮削分工：点「入库」后由独立的入库读取阶段 8 路并发下载 NFO 到内存解析元数据，封面/剧照只登记 mom115:// 在线地址、由列表与详情按需在线预览，不下载到本地；产物齐全条目不再进入在线刮削队列。扫描判定产物不齐的条目不再逐条复列 115，直接由「刮削」在线源补齐。扫描结果跨轮持久化合并，重新扫描不会清空上一轮未刮削记录。")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Stepper("最大扫描深度：\(settings.config.maxScanDepth)", value: Binding(
                                get: { settings.config.maxScanDepth },
                                set: { value in settings.update { $0.maxScanDepth = min(16, max(1, value)) } }
                            ), in: 1...16)
                            Stepper("请求超时：\(Int(settings.config.requestTimeout)) 秒", value: Binding(
                                get: { settings.config.requestTimeout },
                                set: { value in settings.update { $0.requestTimeout = min(120, max(5, value)) } }
                            ), in: 5...120, step: 5)
                            Toggle("优先读取已有 NFO", isOn: Binding(
                                get: { settings.config.extractNFO },
                                set: { value in settings.update { $0.extractNFO = value } }
                            ))
                            Toggle("保留已有产物", isOn: Binding(
                                get: { settings.config.keepExistingArtifacts },
                                set: { value in settings.update { $0.keepExistingArtifacts = value } }
                            ))
                            Toggle("按番号建文件夹", isOn: Binding(
                                get: { settings.config.organizeIntoCodeFolder },
                                set: { value in settings.update { $0.organizeIntoCodeFolder = value } }
                            ))
                            Divider()
                            VStack(alignment: .leading, spacing: Space.xs) {
                                Text("自定义番号识别规则")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("一行一条正则，最多 \(PeachCodeRules.codePatternLimit) 条、每条 \(PeachCodeRules.codePatternMaxLength) 字符；支持 (?<code>...) 命名组，未写命名组时取第一个捕获组。命中的片段仍会再走标准番号校验，因此不会把随机文字直接当番号。")
                                    .font(.caption)
                                    .foregroundStyle(TextColor.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                TextEditor(text: $patternDraft)
                                    .font(.system(.footnote, design: .monospaced))
                                    .frame(minHeight: 96)
                                    .padding(6)
                                    .background(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous).fill(Color.primary.opacity(0.04)))
                                    .overlay(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous).stroke(Color.primary.opacity(0.12), lineWidth: 0.8))
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                HStack(spacing: Space.sm) {
                                    Button("保存自定义规则") { saveCodePatterns() }
                                        .buttonStyle(NativeLiquidGlassButtonStyle(.regular))
                                    Button("清空") {
                                        patternDraft = ""
                                        settings.update { $0.codePatterns = [] }
                                        patternMessage = "已清空"
                                        patternMessageIsError = false
                                    }
                                    .buttonStyle(NativeLiquidGlassButtonStyle(.regular))
                                }
                                if !patternMessage.isEmpty {
                                    Text(patternMessage)
                                        .font(.caption)
                                        .foregroundStyle(patternMessageIsError ? Color.red : TextColor.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .font(.subheadline)
                    }

                    sectionHeader("产物")
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            artifactToggle("NFO", scrape: \.scrapeNFO, upload: \.uploadNFO)
                            Divider()
                            artifactToggle("封面", scrape: \.scrapePoster, upload: \.uploadPoster)
                            Divider()
                            artifactToggle("剧照", scrape: \.scrapeStill, upload: \.uploadStill)
                            Divider()
                            artifactToggle("中文字幕", scrape: \.scrapeSubtitle, upload: \.uploadSubtitle)
                            Divider()
                            Toggle("刮削完成后自动上传产物到 115", isOn: Binding(
                                get: { settings.config.autoUploadArtifacts },
                                set: { value in settings.update { $0.autoUploadArtifacts = value } }
                            ))
                            .font(.subheadline)
                            Stepper("上传并发上限：\(settings.config.maxUploadConcurrent)", value: Binding(
                                get: { settings.config.maxUploadConcurrent },
                                set: { value in settings.update { $0.maxUploadConcurrent = min(6, max(1, value)) } }
                            ), in: 1...6)
                            .font(.subheadline)
                            Text("115 上传支持多通道并发：同一番号的 NFO、封面、剧照与字幕可同时上传，多个番号共享全部通道；实际并发取上方上限与内存守卫的较小值，内存紧张时自动降为 1 路。")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Toggle("自动续传待上传任务", isOn: Binding(
                                get: { settings.config.autoResumePendingUploads },
                                set: { value in settings.update { $0.autoResumePendingUploads = value } }
                            ))
                            .font(.subheadline)
                        }
                    }

                    sectionHeader("内存守卫与看门狗")
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("内存守卫：每 2 秒采样可用内存与进程占用。可用 <256MB 进入警戒；<64MB 或进程 >65% 强制降级，刮削/上传降为 1 路并压缩剧照长边；连续 3 次采样可用 >320MB、进程 <55%，且持续 30 秒才解除降级。")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("主线程看门狗：主线程每 0.5 秒打一次点，超过 2.5 秒无响应就写 app.log；阻塞期间每 3 秒记录一次，恢复时记录总卡死秒数。只观测，不参与业务同步。")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Divider()
                            Text("当前可用 \(memory.snapshot.availableMB)MB / 总 \(memory.snapshot.totalMB)MB · 进程 \(memory.snapshot.processMB)MB")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                            Text("当前刮削并发 \(memory.snapshot.scrapeConcurrency) · 内存允许上传并发 \(memory.snapshot.uploadConcurrency) · 剧照长边 \(memory.snapshot.stillMaxEdge)px")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                            Text("判定：\(memory.snapshot.reason) · 看门狗累计超时 \(watchdog.totalTimeouts) 次")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                        }
                    }
                }
                .padding(Space.margin)
            }
        }
        .navigationTitle("刮削与元数据")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .onAppear {
            patternDraft = settings.config.codePatterns.joined(separator: "\n")
        }
    }

    private func saveCodePatterns() {
        let lines = patternDraft.components(separatedBy: .newlines)
        let cleaned = PeachCodeRules.normaliseCodePatternList(lines)
        if let message = PeachCodeRules.codePatternValidationMessage(lines) {
            patternMessage = message
            patternMessageIsError = true
            return
        }
        settings.update { $0.codePatterns = cleaned }
        patternDraft = cleaned.joined(separator: "\n")
        patternMessage = cleaned.isEmpty ? "已清空" : "已保存 \(cleaned.count) 条规则，下次扫描与刮削自动使用"
        patternMessageIsError = false
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.primary)
    }

    private func artifactToggle(_ title: String, scrape: WritableKeyPath<PeachArtifactConfig, Bool>, upload: WritableKeyPath<PeachArtifactConfig, Bool>) -> some View {
        HStack(spacing: Space.xs) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer()
            Toggle("刮削", isOn: Binding(
                get: { settings.config.artifactConfig[keyPath: scrape] },
                set: { value in settings.update { $0.artifactConfig[keyPath: scrape] = value } }
            ))
            .labelsHidden()
            Text("上传")
                .font(.caption)
                .foregroundStyle(TextColor.secondary)
            Toggle("上传", isOn: Binding(
                get: { settings.config.artifactConfig[keyPath: upload] },
                set: { value in settings.update { $0.artifactConfig[keyPath: upload] = value } }
            ))
            .labelsHidden()
        }
    }
}

// MARK: - 5.1 数据分组：115 网盘登录凭证导出 / 导入

public struct PeachCredentialTransferView: View {
    @StateObject private var store = Peach115AccountStore.shared
    @State private var exportURL: URL?

    public init() {}

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("本机凭证库")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("已保存 \(store.accounts.count) 个 115 账号，Cookie 存于系统 Keychain。导出文件仅包含本机已登录账号的登录态，请妥善保管。")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                            if store.accounts.isEmpty {
                                Text("尚未登录 115 账号，请先到「文件源」添加。")
                                    .font(.subheadline)
                                    .foregroundStyle(TextColor.secondary)
                            } else {
                                ForEach(store.accounts) { account in
                                    HStack {
                                        Text(account.nickname.isEmpty ? "115 账号" : account.nickname)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text(store.activeAccount?.id == account.id ? "当前" : "已保存")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(store.activeAccount?.id == account.id ? Brand.accentText : TextColor.secondary)
                                    }
                                }
                            }
                        }
                    }
                    HStack(spacing: Space.sm) {
                        Button {
                            guard let url = Peach115CredentialTransfer.exportCredentials() else {
                                Peach115CredentialURLHandler.presentAlert(title: "导出失败", message: "没有可导出的 115 登录凭证，请先登录 115 网盘。")
                                return
                            }
                            exportURL = url
                        } label: {
                            Label("导出凭证", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(NativeLiquidGlassButtonStyle(.prominent))
                        .disabled(store.accounts.isEmpty)

                        Button {
                            beginImportCredential()
                        } label: {
                            Label("导入凭证", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(NativeLiquidGlassButtonStyle(.regular))
                    }

                    Text("导出文件为 .peachck，保存在 Documents 目录，可分享或拷贝到其它设备后导入恢复。")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                        .padding(.horizontal, Space.xs)
                }
                .padding(Space.margin)
            }
        }
        .navigationTitle("网盘登录凭证")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .sheet(item: Binding(
            get: { exportURL.map { PeachShareItem(url: $0) } },
            set: { if $0 == nil { exportURL = nil } }
        )) { item in
            PeachShareSheet(items: [item.url])
        }
    }

    private func beginImportCredential() {
        PeachLog("115 凭证导入按钮点击")
        PeachDocumentPickerSession.present { url in
            importCredentialFile(url)
        } onCancel: {
            PeachLog("115 凭证导入未选择文件")
        }
    }

    private func importCredentialFile(_ url: URL) {
        let filename = url.lastPathComponent
        PeachLog("115 凭证导入开始 file=\(filename)")
        Task.detached(priority: .userInitiated) {
            let result = await Peach115CredentialTransfer.importCredentials(from: url)
            await MainActor.run {
                PeachLog("115 凭证导入结束 file=\(filename) imported=\(result.imported) invalid=\(result.invalid)")
                // 等系统文件选择器完成收起后再弹结果，避免提示被选择器遮挡。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    Peach115CredentialURLHandler.presentAlert(title: result.title, message: result.message)
                }
            }
        }
    }
}

struct PeachShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct PeachShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 5.1 数据分组：媒体库统计 / 扫描流量 / 缓存

public struct PeachLibraryStatsView: View {
    @StateObject private var library = PeachLibraryStore.shared
    @StateObject private var memory = PeachMemoryGovernor.shared

    public init() {}

    private var localCount: Int {
        library.items.filter { $0.record.source == .local }.count
    }

    private var cloudCount: Int {
        library.items.filter { $0.record.source == .cloud115 }.count
    }

    public var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            statRow("媒体库总条目（含候选）", "\(library.items.count)")
                            Divider()
                            statRow("已入库", "\(library.importedItems.count)")
                            Divider()
                            statRow("待读 115 产物", "\(library.hydrationItems.count)")
                            Divider()
                            statRow("待刮削 / 失败", "\(library.unscrapedItems.count)")
                            Divider()
                            statRow("本地媒体", "\(localCount)")
                            Divider()
                            statRow("115 网盘", "\(cloudCount)")
                        }
                    }
                    Text("已入库只统计完成 115 产物读取的条目；扫描候选、待读产物与待刮削单独列出，重新扫描不会重复计入已入库。")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                        .padding(.horizontal, Space.xxs)
                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("内存与扫描状态")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("可用 \(memory.snapshot.availableMB)MB / 总 \(memory.snapshot.totalMB)MB · 进程 \(memory.snapshot.processMB)MB")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                            Text("刮削并发 \(memory.snapshot.scrapeConcurrency) · 上传并发 \(memory.snapshot.uploadConcurrency) · 剧照长边 \(memory.snapshot.stillMaxEdge)px")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                            Text("判定：\(memory.snapshot.reason)")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                        }
                    }
                }
                .padding(Space.margin)
            }
        }
        .navigationTitle("媒体库统计")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
    }

    private func statRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(TextColor.secondary)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .frame(minHeight: 28)
    }
}
