import SwiftUI
import UIKit
import MOMDesign
import MOMPlayer

// MARK: - 详情模型
struct BuyGuaPlaybackRequest: Identifiable {
    let id = UUID()
    let videoID: String
    let title: String
    let resolved: BuyGuaResolvedVideo
}

public struct BuyGuaImageViewerPayload: Identifiable {
    public let id = UUID()
    public let urls: [String]
    public let startIndex: Int
    public let sourceID: String
    public let title: String

    public init(urls: [String], startIndex: Int = 0, sourceID: String = "buygua-image-viewer", title: String = "") {
        self.urls = urls
        self.startIndex = startIndex
        self.sourceID = sourceID
        self.title = title
    }
}

@MainActor
final class BuyGuaDetailModel: ObservableObject {
    let item: BuyGuaItem
    @Published var blocks: [BuyGuaBlock] = []
    @Published var hasVideoBlock = false
    @Published var videoID: String?
    @Published var isLoading = false
    @Published var errorText: String?
    @Published var toast: String?
    @Published var playback: BuyGuaPlaybackRequest?
    @Published var viewer: BuyGuaImageViewerPayload?
    @Published var sharePayload: BuyGuaSharePayload?
    @Published var isResolving = false
    @Published var isDownloading = false
    @Published var downloadProgress: Double = 0
    @Published var downloadingVideoID: String?

    private let resolver = BuyGuaPlaybackResolver()
    private var didStart = false
    private var taskGeneration = UUID()

    init(item: BuyGuaItem) {
        self.item = item
        if let cached = BuyGuaService.shared.cachedDetail(for: item) {
            blocks = cached.blocks
            hasVideoBlock = cached.hasVideoBlock
            videoID = cached.videoID
            isLoading = false
        } else {
            isLoading = true
        }
    }

    func start() async {
        guard !didStart else { return }
        didStart = true
        if !blocks.isEmpty { return }
        await load()
    }

    func load() async {
        let token = UUID()
        taskGeneration = token
        isLoading = true
        errorText = nil
        do {
            let detail = try await BuyGuaService.shared.loadDetail(item: item)
            guard taskGeneration == token else { return }
            blocks = detail.blocks
            hasVideoBlock = detail.hasVideoBlock
            videoID = detail.videoID
        } catch {
            guard taskGeneration == token else { return }
            if !Task.isCancelled {
                errorText = error.localizedDescription
            }
        }
        if taskGeneration == token {
            isLoading = false
        }
    }

    func retry() async {
        BuyGuaService.shared.clearAllCaches()
        didStart = true
        await load()
    }

    func play(videoID: String) async {
        guard !isResolving else { return }
        isResolving = true
        defer { isResolving = false }
        do {
            let resolved = try await resolver.resolve(item: item, videoID: videoID, forceFresh: true)
            playback = BuyGuaPlaybackRequest(videoID: videoID, title: item.title, resolved: resolved)
        } catch {
            if !Task.isCancelled {
                showToast(error.localizedDescription)
            }
        }
    }

    func downloadVideo(videoID: String) async {
        guard !isDownloading else { return }
        isDownloading = true
        downloadingVideoID = videoID
        downloadProgress = 0
        defer {
            isDownloading = false
            downloadingVideoID = nil
        }
        do {
            let resolved = try await resolver.resolve(item: item, videoID: videoID, forceFresh: true)
            let destination = try await BuyGuaVideoDownloader.shared.download(
                resolved: resolved,
                title: item.title,
                itemID: item.id
            ) { [weak self] value in
                Task { @MainActor [weak self] in
                    self?.downloadProgress = value
                }
            }
            showToast("已下载到本地下载文件夹：\(destination.lastPathComponent)")
        } catch is CancellationError {
            // 用户离开页面或系统取消，不弹错误
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func openViewer(urlString: String, allURLs: [String], sourceID: String) {
        let urls = allURLs.isEmpty ? [urlString] : allURLs
        let index = urls.firstIndex(of: urlString) ?? 0
        viewer = BuyGuaImageViewerPayload(urls: urls, startIndex: index, sourceID: sourceID, title: item.title)
    }

    func share(_ image: UIImage) {
        sharePayload = BuyGuaSharePayload(items: [image])
    }

    func sharePage() {
        if let url = URL(string: item.detailURLString) {
            sharePayload = BuyGuaSharePayload(items: [url])
        }
    }

    func downloadImage(urlString: String) async {
        do {
            let destination = try await BuyGuaImageDownloader.download(urlString: urlString, preferredName: item.title)
            showToast("已下载到本地下载文件夹：\(destination.lastPathComponent)")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func showToast(_ text: String) {
        toast = text
        let expected = text
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            if self?.toast == expected {
                self?.toast = nil
            }
        }
    }
}

// MARK: - 详情页
public struct BuyGuaDetailView: View {
    let item: BuyGuaItem
    @StateObject private var model: BuyGuaDetailModel
    @Namespace private var zoomNamespace

    public init(item: BuyGuaItem) {
        self.item = item
        _model = StateObject(wrappedValue: BuyGuaDetailModel(item: item))
    }

    public var body: some View {
        ZStack {
            BuyGuaBlurredCoverBackground(coverRemote: item.coverRemote)

            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.md) {
                        if model.isLoading, model.blocks.isEmpty {
                            loadingCard
                        } else if let error = model.errorText, model.blocks.isEmpty {
                            errorCard(error)
                        } else {
                            articleCard
                        }
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.top, Space.xs)
                    .padding(.bottom, Space.xxxl)
                }
            }

            bottomStatus
        }
        .navigationTitle(item.title.isEmpty ? "买瓜" : item.title)
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    model.sharePage()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.body.weight(.semibold))
                }
                .accessibilityLabel("分享页面")
            }
        }
        .task { await model.start() }
        .momZoomNavigation(item: $model.playback) { request in
            BuyGuaPlayerView(
                item: item,
                videoID: request.videoID,
                title: request.title,
                initial: request.resolved
            )
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            .momZoomDestination(id: "buygua-player", in: zoomNamespace)
            .momZoomFullScreenChrome()
        }
        .momZoomNavigation(item: $model.viewer) { payload in
            BuyGuaImageViewer(payload: payload)
                .momZoomDestination(id: payload.sourceID, in: zoomNamespace)
                .momZoomFullScreenChrome()
        }
        .sheet(item: $model.sharePayload) { payload in
            BuyGuaShareSheet(items: payload.items)
        }
    }

    // MARK: 顶栏

    // MARK: 正文卡片

    private var articleCard: some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: Space.md) {
                Text(item.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                metaRow

                if let videoID = model.videoID {
                    videoActionRow(videoID: videoID)
                }

                let visibleBlocks = model.blocks.filter { $0.kind != .video }
                let imageURLs = visibleBlocks.filter { $0.kind == .image }.map(\.value)
                if visibleBlocks.isEmpty, model.videoID == nil, !model.isLoading {
                    Text("这条内容没有正文")
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                } else {
                    ForEach(visibleBlocks) { block in
                        switch block.kind {
                        case .text:
                            Text(block.value)
                                .font(.body)
                                .foregroundStyle(.primary.opacity(0.92))
                                .lineSpacing(5)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        case .image:
                            BuyGuaContentImage(
                                urlString: block.value,
                                alt: block.alt,
                                onTap: { _ in
                                    model.openViewer(
                                        urlString: block.value,
                                        allURLs: imageURLs,
                                        sourceID: buyGuaImageZoomID(block)
                                    )
                                },
                                onShare: { model.share($0) },
                                onSave: { _ in
                                    Task { await model.downloadImage(urlString: block.value) }
                                }
                            )
                            .momZoomSource(
                                id: buyGuaImageZoomID(block),
                                in: zoomNamespace,
                                cornerRadius: 16
                            )
                        case .video:
                            EmptyView()
                        }
                    }
                }
            }
        }
    }

    private func buyGuaImageZoomID(_ block: BuyGuaBlock) -> String {
        "buygua-image-\(block.id)"
    }

    private var metaRow: some View {
        HStack(spacing: Space.xs) {
            Text("买瓜")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Brand.accentText)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(Brand.accent.opacity(0.14)))
            if !item.dateText.isEmpty {
                Text(item.dateText)
                    .font(.caption2)
                    .foregroundStyle(TextColor.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private func videoActionRow(videoID: String) -> some View {
        HStack(spacing: Space.sm) {
            Button {
                Task { await model.play(videoID: videoID) }
            } label: {
                HStack(spacing: Space.xs) {
                    if model.isResolving {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Brand.onAccentControl)
                    } else {
                        Image(systemName: "play.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    Text("播放视频")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Brand.onAccentControl)
                .padding(.horizontal, Space.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 48)
                .background(Capsule().fill(Brand.accentControl))
                .contentShape(Capsule())
            }
            .buttonStyle(BuyGuaPressStyle())
            .momZoomCapsuleSource(id: "buygua-player", in: zoomNamespace, height: 48)
            .disabled(model.isResolving)
            .accessibilityLabel("播放视频")

            Button {
                Task { await model.downloadVideo(videoID: videoID) }
            } label: {
                Group {
                    if model.isDownloading, model.downloadingVideoID == videoID {
                        if model.downloadProgress > 0 {
                            Text("\(Int(model.downloadProgress * 100))%")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.primary)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                    } else {
                        Image(systemName: "arrow.down.circle")
                            .momScaledFont(18, weight: .semibold)
                            .foregroundStyle(.primary)
                    }
                }
                .frame(width: 40, height: 40)
                .modifier(BuyGuaGlassCircle())
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(BuyGuaPressStyle())
            .disabled(model.isDownloading)
            .accessibilityLabel(model.isDownloading ? "正在下载视频" : "下载视频")
        }
    }

    // MARK: 状态卡

    private var loadingCard: some View {
        GlassCard(radius: Radius.card, padding: Space.lg) {
            HStack(spacing: Space.sm) {
                ProgressView()
                    .tint(Brand.accentText)
                Text("正在加载正文…")
                    .font(.subheadline)
                    .foregroundStyle(TextColor.secondary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 96)
        }
    }

    private func errorCard(_ message: String) -> some View {
        GlassCard(radius: Radius.card, padding: Space.lg) {
            VStack(spacing: Space.sm) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title2)
                    .foregroundStyle(TextColor.secondary)
                Text("正文加载失败")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    Task { await model.retry() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                        Text("重试")
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .frame(height: 38)
                    .modifier(BuyGuaGlassCapsule())
                }
                .buttonStyle(BuyGuaPressStyle())
                .accessibilityLabel("重试")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.xs)
        }
    }

    // MARK: 底部浮层

    @ViewBuilder
    private var bottomStatus: some View {
        VStack {
            Spacer()
            if model.isDownloading {
                HStack(spacing: Space.xs) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.primary)
                    Text(model.downloadProgress > 0
                         ? "下载中 \(Int(model.downloadProgress * 100))%"
                         : "正在解析视频…")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, Space.md)
                .frame(height: 40)
                .modifier(BuyGuaGlassCapsule())
                .padding(.bottom, Space.lg)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let toast = model.toast {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, Space.md)
                    .padding(.vertical, Space.xs)
                    .modifier(BuyGuaGlassCapsule())
                    .padding(.horizontal, Space.lg)
                    .padding(.bottom, Space.lg)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: model.isDownloading)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: model.toast)
    }
}

// MARK: - 全屏图片查看（对齐 One 评论区图片查看器）

/// 参照 One 评论区图片查看页：
/// 液态玻璃底、左右滑动切图、下滑关闭、双指缩放、双击 2.4x 放大、放大后拖拽平移；
/// 顶部提供关闭 / 分享 / 保存液态玻璃按钮，多图时底部显示页码圆点。
public struct BuyGuaImageViewer: View {
    let urls: [String]
    let title: String
    let imageLoader: ((String) async -> UIImage?)?
    let cachedImage: ((String) -> UIImage?)?
    let saveHandler: ((String, String) async throws -> URL)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index: Int
    @State private var slideDirection: Int = 1
    @State private var loadedImages: [String: UIImage] = [:]
    @State private var sharePayload: BuyGuaSharePayload?
    @State private var toast: String?
    @State private var isSaving = false

    public init(
        payload: BuyGuaImageViewerPayload,
        imageLoader: ((String) async -> UIImage?)? = nil,
        cachedImage: ((String) -> UIImage?)? = nil,
        saveHandler: ((String, String) async throws -> URL)? = nil
    ) {
        self.urls = payload.urls
        self.title = payload.title
        self.imageLoader = imageLoader
        self.cachedImage = cachedImage
        self.saveHandler = saveHandler
        let upper = max(payload.urls.count - 1, 0)
        _index = State(initialValue: min(max(payload.startIndex, 0), upper))
    }

    private func cached(_ urlString: String) -> UIImage? {
        if let cachedImage { return cachedImage(urlString) }
        return BuyGuaImageLoader.shared.cachedImage(for: urlString)
    }

    private func load(_ urlString: String) async -> UIImage? {
        if let imageLoader { return await imageLoader(urlString) }
        return await BuyGuaImageLoader.shared.loadImage(urlString: urlString)
    }

    private var currentURLString: String? {
        guard urls.indices.contains(index) else { return nil }
        return urls[index]
    }

    private var currentImage: UIImage? {
        guard let currentURLString else { return nil }
        return loadedImages[currentURLString] ?? cached(currentURLString)
    }

    public var body: some View {
        ZStack {
            BuyGuaViewerGlassBackground()
                .ignoresSafeArea()

            if urls.indices.contains(index) {
                let url = urls[index]
                BuyGuaGlassImageViewerPage(
                    urlString: url,
                    resetToken: index,
                    cachedImage: { cached(url) },
                    imageLoader: { await load(url) },
                    onImageLoaded: { image in
                        loadedImages[url] = image
                    },
                    onDismiss: { dismiss() },
                    onPage: step
                )
                .id(url)
                .transition(imageTransition)
                .padding(.horizontal, Space.xs)
                .padding(.vertical, 56)
            }

            VStack {
                HStack(spacing: Space.xs) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .momScaledFont(16, weight: .semibold)
                            .foregroundStyle(.primary)
                            .frame(width: 40, height: 40)
                            .modifier(BuyGuaGlassCircle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(BuyGuaPressStyle())
                    .accessibilityLabel("关闭")

                    Spacer(minLength: 0)

                    Button {
                        guard let image = currentImage else {
                            showToast("图片加载中")
                            return
                        }
                        sharePayload = BuyGuaSharePayload(items: [image])
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .momScaledFont(16, weight: .semibold)
                            .foregroundStyle(.primary)
                            .frame(width: 40, height: 40)
                            .modifier(BuyGuaGlassCircle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(BuyGuaPressStyle())
                    .accessibilityLabel("分享")

                    Button {
                        save()
                    } label: {
                        Group {
                            if isSaving {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.primary)
                            } else {
                                Image(systemName: "arrow.down.circle")
                                    .momScaledFont(17, weight: .semibold)
                                    .foregroundStyle(.primary)
                            }
                        }
                        .frame(width: 40, height: 40)
                        .modifier(BuyGuaGlassCircle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(BuyGuaPressStyle())
                    .disabled(isSaving)
                    .accessibilityLabel("下载到本地")
                }
                .padding(.horizontal, Space.md)
                .padding(.top, Space.sm)

                Spacer()

                if let toast {
                    Text(toast)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, Space.md)
                        .padding(.vertical, Space.xs)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, Space.sm)
                        .transition(.opacity)
                }

                if urls.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(urls.indices, id: \.self) { i in
                            Circle()
                                .fill(i == index ? Color.primary : Color.primary.opacity(0.35))
                                .frame(width: i == index ? 7 : 6, height: i == index ? 7 : 6)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .modifier(BuyGuaGlassCapsule())
                    .padding(.bottom, Space.md)
                }
            }
            .animation(Motion.toast, value: toast)
        }
        .sheet(item: $sharePayload) { payload in
            BuyGuaShareSheet(items: payload.items)
        }
    }

    private var imageTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let insertion: Edge = slideDirection > 0 ? .trailing : .leading
        let removal: Edge = slideDirection > 0 ? .leading : .trailing
        return .asymmetric(
            insertion: .move(edge: insertion).combined(with: .opacity).combined(with: .scale(scale: 0.96)),
            removal: .move(edge: removal).combined(with: .opacity).combined(with: .scale(scale: 0.96))
        )
    }

    private func step(_ delta: Int) {
        let next = min(max(index + delta, 0), max(urls.count - 1, 0))
        guard next != index else { return }
        slideDirection = next > index ? 1 : -1
        withAnimation(reduceMotion ? Animation.spring(response: 0.2, dampingFraction: 1) : Motion.imageRatio) {
            index = next
        }
    }

    private func save() {
        guard !isSaving else { return }
        guard let urlString = currentURLString else {
            showToast("图片地址无效")
            return
        }
        isSaving = true
        Task {
            do {
                let destination: URL
                if let saveHandler {
                    destination = try await saveHandler(urlString, "\(title)-\(index + 1)")
                } else {
                    destination = try await BuyGuaImageDownloader.download(
                        urlString: urlString,
                        preferredName: "\(title)-\(index + 1)"
                    )
                }
                await MainActor.run {
                    isSaving = false
                    showToast("已下载到本地下载文件夹：\(destination.lastPathComponent)")
                }
            } catch {
                await MainActor.run {
                    isSaving = false
                    showToast(error.localizedDescription)
                }
            }
        }
    }

    private func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 1_700_000_000)
            if toast == text { toast = nil }
        }
    }
}

private struct BuyGuaViewerGlassBackground: View {
    var body: some View {
        if #available(iOS 26.0, *) {
            Rectangle()
                .fill(Color.clear)
                .glassEffect(.regular, in: Rectangle())
        } else {
            Rectangle()
                .fill(.ultraThinMaterial)
        }
    }
}

private struct BuyGuaGlassImageViewerPage: View {
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let urlString: String
    let resetToken: Int
    let cachedImage: () -> UIImage?
    let imageLoader: () async -> UIImage?
    let onImageLoaded: (UIImage) -> Void
    let onDismiss: () -> Void
    let onPage: (Int) -> Void

    @State private var image: UIImage?
    @State private var failed = false
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var dragTranslation: CGSize = .zero

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .blur(radius: privacyMode ? 24 : 0)
                        .animation(Motion.control, value: privacyMode)
                        .scaleEffect(scale)
                        .offset(
                            x: offset.width + dragTranslation.width,
                            y: offset.height + dragTranslation.height
                        )
                        .accessibilityLabel("正文图片")
                } else if failed {
                    Button {
                        Task { await load(force: true) }
                    } label: {
                        VStack(spacing: Space.xs) {
                            Image(systemName: "arrow.clockwise")
                                .font(.title3.weight(.semibold))
                            Text("图片加载失败，点击重试")
                                .font(.footnote)
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, Space.md)
                        .padding(.vertical, Space.sm)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(BuyGuaPressStyle())
                } else {
                    ProgressView()
                        .tint(.primary)
                }
                if privacyMode, image != nil {
                    PrivacyLockOverlay(maxSize: 56)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(dragGesture)
            .simultaneousGesture(magnificationGesture)
            .onTapGesture(count: 2) {
                withAnimation(reduceMotion ? nil : Motion.imageRatio) {
                    if scale > 1.01 {
                        scale = 1
                        offset = .zero
                    } else {
                        scale = 2.4
                    }
                    lastScale = scale
                    lastOffset = offset
                }
            }
        }
        .task(id: urlString) {
            await load(force: false)
        }
        .onChange(of: resetToken) { _ in
            resetZoom()
        }
    }

    private func load(force: Bool) async {
        if !force, let cached = cachedImage() {
            image = cached
            failed = false
            onImageLoaded(cached)
            return
        }
        if image == nil || force {
            failed = false
        }
        if let loaded = await imageLoader() {
            image = loaded
            failed = false
            onImageLoaded(loaded)
        } else if image == nil {
            failed = true
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if scale > 1.01 {
                    offset = CGSize(
                        width: lastOffset.width + value.translation.width,
                        height: lastOffset.height + value.translation.height
                    )
                } else {
                    dragTranslation = value.translation
                }
            }
            .onEnded { value in
                if scale > 1.01 {
                    lastOffset = offset
                    return
                }

                let dx = value.translation.width
                let dy = value.translation.height
                if abs(dy) > abs(dx) * 1.15, dy > 100 {
                    onDismiss()
                } else if abs(dx) > 60, abs(dx) > abs(dy) {
                    onPage(dx < 0 ? 1 : -1)
                }
                withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.86)) {
                    dragTranslation = .zero
                }
            }
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(max(lastScale * value, 1), 4)
            }
            .onEnded { _ in
                if scale <= 1.01 {
                    scale = 1
                    offset = .zero
                    lastOffset = .zero
                }
                lastScale = scale
            }
    }

    private func resetZoom() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
        dragTranslation = .zero
    }
}

// MARK: - 播放器封装
struct BuyGuaPlayerView: View {
    let item: BuyGuaItem
    let videoID: String
    let title: String
    let initial: BuyGuaResolvedVideo

    @AppStorage("mom.privacyMode") private var privacyMode = false

    var body: some View {
        MOMPlayerView(
            title: title,
            episode: 1,
            totalEpisodes: 1,
            autoNext: false,
            autoplay: true,
            showsCloseButton: true,
            closeSymbol: "chevron.left",
            resumeAt: BuyGuaProgressStore.read(videoID: videoID, episode: 1),
            privacyMode: privacyMode,
            load: { _ in
                try await BuyGuaPlaybackPlanBuilder.make(
                    item: item,
                    videoID: videoID,
                    title: title,
                    initial: initial,
                    forceFresh: false
                )
            },
            recover: { _ in
                try? await BuyGuaPlaybackPlanBuilder.make(
                    item: item,
                    videoID: videoID,
                    title: title,
                    initial: initial,
                    forceFresh: true
                )
            },
            failureMapper: { error, status in
                MOMPlayerFailure.generic(error, status: status)
            },
            onProgress: { _, seconds in
                BuyGuaProgressStore.write(videoID: videoID, episode: 1, seconds: seconds)
            },
            onFinished: nil,
            onClose: nil
        )
    }
}

// MARK: - 播放计划构建
enum BuyGuaPlaybackPlanBuilder {
    static func make(
        item: BuyGuaItem,
        videoID: String,
        title: String,
        initial: BuyGuaResolvedVideo,
        forceFresh: Bool
    ) async throws -> MOMPlayerPlan {
        let resolved: BuyGuaResolvedVideo
        if forceFresh {
            let service = BuyGuaService.shared
            service.clearPlaybackCache()
            resolved = try await service.resolveVideo(item: item, videoID: videoID)
        } else {
            resolved = initial
        }
        let headers = BuyGuaService.shared.mediaHeaders()
        let source = MOMPlayerSource(
            id: "buygua-\(item.id)-\(videoID)",
            url: resolved.url,
            headers: headers,
            subtitleCode: videoID,
            subtitleTitle: title,
            label: resolved.format == "mp4" ? "买瓜 MP4" : "买瓜 HLS",
            fastStart: true
        )
        BuyGuaLog.write("播放计划 id=\(item.id) videoID=\(videoID) host=\(resolved.url.host ?? "-") format=\(resolved.format)")
        return MOMPlayerPlan(
            episode: 1,
            totalEpisodes: 1,
            title: title,
            subtitle: "买瓜 · 51吃瓜",
            sources: [source]
        )
    }
}

// MARK: - 续播进度
enum BuyGuaProgressStore {
    private static func key(videoID: String, episode: Int) -> String {
        "MOMBuyGua.progress.\(videoID).\(episode)"
    }

    static func read(videoID: String, episode: Int) -> Double {
        UserDefaults.standard.double(forKey: key(videoID: videoID, episode: episode))
    }

    static func write(videoID: String, episode: Int, seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        UserDefaults.standard.set(seconds, forKey: key(videoID: videoID, episode: episode))
    }
}