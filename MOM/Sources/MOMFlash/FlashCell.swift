import AVFoundation
import Combine
import SwiftUI
import UIKit
import MOMDesign

// MARK: - 播放层
/// fill = true 时按比例放大铺满并裁掉多余部分（不拉伸）；
/// fill = false 时完整显示，留白交给背景。
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    var fill: Bool = false
    var onReadyForDisplay: ((Bool) -> Void)? = nil

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.onReadyForDisplay = onReadyForDisplay
        view.attach(player, fill: fill)
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        uiView.onReadyForDisplay = onReadyForDisplay
        uiView.attach(player, fill: fill)
    }
}

final class PlayerContainerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    private var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
    private var readyObservation: NSKeyValueObservation?
    private weak var attachedPlayer: AVPlayer?
    var onReadyForDisplay: ((Bool) -> Void)?

    func attach(_ player: AVPlayer, fill: Bool) {
        isOpaque = false
        backgroundColor = .clear
        playerLayer?.backgroundColor = UIColor.clear.cgColor
        let gravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        if attachedPlayer !== player || playerLayer?.player !== player {
            attachedPlayer = player
            // 重建播放器时 AVPlayerLayer 的 isReadyForDisplay 可能不会再次翻转，
            // 必须先把旧观察和旧 player 清掉，再挂新 player 并重新观察首帧。
            readyObservation?.invalidate()
            readyObservation = nil
            playerLayer?.player = nil
            playerLayer?.player = player
        }
        if playerLayer?.videoGravity != gravity { playerLayer?.videoGravity = gravity }
        if readyObservation == nil, let playerLayer {
            readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                let ready = layer.isReadyForDisplay
                DispatchQueue.main.async {
                    self?.onReadyForDisplay?(ready)
                }
            }
        }
    }
}

// MARK: - 单条视频
/// 竖屏：整屏居中，按素材原始尺寸显示（只缩不放），不避让底栏。
/// 横屏：铺满整屏，等比放大裁切，不拉伸。
/// 单击显示/隐藏控件；双击播放暂停；左右滑动拖动进度。
struct FlashCell: View {
    let item: FlashItem
    let isActive: Bool
    var isMuted: Bool = true
    /// 底栏高度：只用于把进度条、控件抬到底栏之上
    var bottomSafe: CGFloat = 0
    /// 左上角刷新：由页面重新拉取并重排
    var onRefresh: () -> Void = {}
    /// 状态栏高度：让顶部按钮避开状态栏
    var topSafe: CGFloat = 0
    /// 页面级常驻按钮由 FlashSection 统一绘制；cell 内不再重复画刷新和动作栏
    var showsPersistentChrome: Bool = true

    @AppStorage("mom.privacyMode") private var privacyMode = false

    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?
    @State private var naturalSize: CGSize = .zero
    @State private var videoAsset: AVURLAsset?
    @State private var playerReady = false
    @State private var thumbImage: UIImage?
    @State private var aspectLoaded = false
    @State private var aspectLoading = false

    // 控件与播放状态
    @State private var showControls = false
    /// 只表示用户主动暂停；缓冲/被系统打断不再改这个状态，避免首帧卡住时误显示成已暂停。
    @State private var isPaused = false
    @State private var isBuffering = false
    @State private var stallTicks = 0
    @State private var lastRecoveryAt: Date?
    @State private var progress: Double = 0
    @State private var currentSeconds: Double = 0
    @State private var isScrubbing = false
    @State private var scrubBase: Double = 0
    @State private var wasPlayingBeforeScrub = true
    @State private var lastTickStep = -1
    @State private var hideTask: Task<Void, Never>?

    // 动作状态
    @State private var isFavorite = false
    @State private var downloadState: DownloadState = .idle
    @State private var recognized: [String]?
    @State private var toast: String?

    @Environment(\.verticalSizeClass) private var vSize

    private enum DownloadState { case idle, working, done, failed }

    private var aspect: CGFloat {
        naturalSize.width > 0 && naturalSize.height > 0
            ? naturalSize.width / naturalSize.height
            : 9.0 / 16.0
    }
    private var isLandscapeVideo: Bool { aspect > 1.02 }
    private var isPortraitDevice: Bool { vSize != .compact }
    private var showsLandscapePrompt: Bool { isLandscapeVideo && isPortraitDevice }
    private var showsPortraitExit: Bool { isLandscapeVideo && !isPortraitDevice }
    private var fillsScreen: Bool { !isPortraitDevice }
    /// 横屏时「竖屏」按钮占住右上角，动作栏整体下移让开
    private var railTopPadding: CGFloat {
        topSafe + Space.xs + (fillsScreen ? 48 : 0)
    }

    private var duration: Double {
        if let item = player?.currentItem,
           item.duration.isNumeric, item.duration.seconds.isFinite, item.duration.seconds > 0 {
            return item.duration.seconds
        }
        return max(Double(item.duration), 1)
    }

    var body: some View {
        GeometryReader { geo in
            Group {
                if fillsScreen {
                    filled(size: geo.size)
                } else {
                    fitted(size: geo.size)
                }
            }

        }
        .clipped()
        .task(id: item.id) {
            isFavorite = FlashFavorites.contains(item.id)
            if let cached = FlashThumbnailCache.shared.image(for: item.thumbURL) {
                thumbImage = cached
            } else if thumbImage == nil {
                thumbImage = await FlashThumbnailCache.shared.load(item.thumbURL)
            }
            guard isActive else { return }
            await loadAspect()
        }
        .onAppear {
            sync(with: isActive)
            if isActive { Task { await loadAspect() } }
        }
        .onChange(of: isActive) { active in
            sync(with: active)
            if active { Task { await loadAspect() } }
        }
        .onChange(of: isMuted) { muted in player?.isMuted = muted }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            resumeAfterForeground()
        }
        .task(id: isActive) {
            // 只有当前激活的 cell 才按 4Hz 刷新进度；非激活/滑走 cell 不再常驻全局 Timer。
            guard isActive else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { break }
                refreshProgress()
            }
        }
        .onDisappear {
            hideTask?.cancel()
            teardown()
        }
    }

    // MARK: 横屏：铺满不拉伸
    private func filled(size: CGSize) -> some View {
        ZStack {
            privacyBlur(media(fill: true))
                .frame(width: size.width, height: size.height)

            gestureLayer(size: size)

            overlayLayer(size: size)
        }
        .overlay(alignment: .topLeading) {
            if showsPortraitExit {
                portraitButton
                    .padding(.leading, Space.md)
                    .padding(.top, topSafe + Space.xs)
            }
        }
    }

    // MARK: 竖屏：整屏居中，原始尺寸
    private func fitted(size: CGSize) -> some View {
        let native = naturalSize.width > 0 && naturalSize.height > 0
            ? naturalSize
            : CGSize(width: size.width, height: size.width / max(aspect, 0.01))
        let scale = min(1, size.width / native.width, size.height / native.height)
        let shownW = max(native.width * scale, 1)
        let shownH = max(native.height * scale, 1)
        // 视频几乎顶满时按钮上提，避免被底栏吃掉
        let buttonY = min(shownH / 2 + 10 + 22, size.height / 2 - 44)

        return ZStack {
            privacyBlur(media(fill: false))
                .frame(width: shownW, height: shownH)
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))

            gestureLayer(size: size)

            if showsLandscapePrompt {
                landscapeButton
                    .offset(y: buttonY)
            }

            overlayLayer(size: size)
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .topLeading) {
            if showsPortraitExit {
                portraitButton
                    .padding(.leading, Space.margin)
                    .padding(.top, topSafe + Space.xs)
            }
        }
    }

    // MARK: 手势层（画面之上、按钮之下，按钮点击不会再被它吃掉）
    private func gestureLayer(size: CGSize) -> some View {
        FlashGestureLayer(
            onSingleTap: { toggleControls() },
            onDoubleTap: { togglePlayback() },
            onScrubBegan: { beginScrub() },
            onScrubChanged: { ratio in
                seek(to: scrubBase + Double(ratio) * duration * 0.9)
            },
            onScrubEnded: { endScrub() }
        )
        .frame(width: size.width, height: size.height)
    }

    // MARK: 隐私模糊（只糊画面，不碰按钮；只能用设置里的开关解除）
    @ViewBuilder
    private func privacyBlur(_ content: some View) -> some View {
        content
            .blur(radius: privacyMode ? 24 : 0)
            .overlay {
                if privacyMode {
                    PrivacyGlassLock(size: 44)
                        .allowsHitTesting(false)
                }
            }
    }

    // MARK: 控件层（进度条避让底栏，动作栏贴右上）
    private func overlayLayer(size: CGSize) -> some View {
        ZStack {

            // 暂停中给个居中提示：与隐私锁同一套原生液态玻璃圆片，不遮挡手势层
            if isPaused && player != nil {
                FlashCenterPlayIndicator()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // 缓冲/等待网络时显示转圈，不自动把界面切成“已暂停”；
            // 网络恢复或超时重建后会自动继续播放。
            if isBuffering && !isPaused && player != nil {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .padding(Space.sm)
                    .background(.black.opacity(0.32), in: Circle())
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if showsPersistentChrome {
                // 左上角刷新（页面级常驻时由 FlashSection 绘制）
                VStack {
                    HStack {
                        refreshButton
                        Spacer()
                    }
                    Spacer()
                }
                .padding(.leading, Space.md)
                .padding(.top, topSafe + Space.xs)

                // 右上动作栏
                VStack(alignment: .trailing, spacing: Space.sm) {
                    actionRail
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.trailing, Space.md)
                .padding(.top, railTopPadding)
            }

            // 底部控制组：播放/暂停按钮 + 进度条，仅这两项随单击显隐
            VStack {
                Spacer()
                VStack(alignment: .leading, spacing: Space.xxs) {
                    HStack(alignment: .center, spacing: Space.sm) {
                        playPauseButton
                            .opacity(showControls ? 1 : 0)
                            .allowsHitTesting(showControls)
                        Spacer(minLength: Space.xs)
                    }
                    progressBar(width: size.width)
                        .opacity(showControls ? 1 : 0)
                        .allowsHitTesting(showControls)
                }
                .padding(.horizontal, Space.margin)
            }
            .padding(.bottom, bottomSafe + Space.sm)

            if let toast {
                Text(toast)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .padding(.horizontal, Space.md)
                    .padding(.vertical, Space.xs)
                    .background(.black.opacity(0.68), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, bottomSafe + 56)
                    .transition(.opacity)
            }

            if let recognized {
                recognizedPanel(recognized)
            }
        }
        .animation(Motion.control, value: showControls)
        .animation(Motion.control, value: isPaused)
        .animation(Motion.control, value: isBuffering)
    }

    // MARK: 动作栏
    private var actionRail: some View {
        // 收藏状态切换时颜色渐变
        VStack(spacing: Space.sm) {
            railButton(
                symbol: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                label: isMuted ? "取消静音" : "静音"
            ) {
                NotificationCenter.default.post(name: .flashToggleMute, object: nil)
            }

            railButton(
                symbol: isFavorite ? "heart.fill" : "heart",
                label: "收藏",
                tint: isFavorite ? .red : .primary
            ) {
                FlashFavorites.toggle(item.id)
                isFavorite = FlashFavorites.contains(item.id)
                Haptics.press()
            }
            .animation(Motion.favorite, value: isFavorite)

            railButton(symbol: downloadSymbol, label: "下载") {
                startDownload()
            }

            railButton(symbol: Self.visionSymbol, label: "识图") {
                startRecognize()
            }

        }
    }

    private var downloadSymbol: String {
        switch downloadState {
        case .idle: return "arrow.down.circle"
        case .working: return "arrow.down.circle.dotted"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle"
        }
    }

    private func railButton(
        symbol: String,
        label: String,
        tint: Color = .primary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .modifier(FlashButtonSurface(kind: .circle))
                .accessibilityLabel(label)
        }
        .buttonStyle(.momRowPress)
    }

    // MARK: 播放 / 暂停（进度条左上方 4pt）
    private var playPauseButton: some View {
        Button(action: togglePlayback) {
            Image(systemName: isPaused ? "play.fill" : "pause.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .modifier(FlashButtonSurface(kind: .circle))
                .accessibilityLabel(isPaused ? "播放" : "暂停")
        }
        .buttonStyle(.momRowPress)
        .opacity(player == nil ? 0 : 1)
        .allowsHitTesting(player != nil)
    }

    // MARK: 刷新（左上角，文字 + 图标）
    private var refreshButton: some View {
        Button {
            Haptics.press()
            onRefresh()
        } label: {
            Label {
                Text("刷新")
            } icon: {
                Image(systemName: "arrow.clockwise")
            }
            .labelStyle(.titleAndIcon)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, Space.md)
            .frame(height: 40)
            .modifier(FlashButtonSurface(kind: .capsule))
            .accessibilityLabel("刷新")
        }
        .buttonStyle(.momRowPress)
    }

    // MARK: 进度条
    private func progressBar(width: CGFloat) -> some View {
        VStack(spacing: Space.xxs) {
            GeometryReader { proxy in
                let w = max(proxy.size.width, 1)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.24))
                        .frame(height: 3)
                    Capsule()
                        .fill(Color.primary)
                        .frame(width: max(3, w * progress), height: 3)
                    Circle()
                        .fill(Color.primary)
                        .frame(width: 11, height: 11)
                        .offset(x: min(max(w * progress - 5.5, 0), w - 11))
                }
                .frame(height: 22)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            beginScrub()
                            let p = min(max(value.location.x / w, 0), 1)
                            applyScrub(progress: p)
                        }
                        .onEnded { _ in endScrub() }
                )
            }
            .frame(height: 22)

            HStack {
                Text(FlashFormat.clock(currentSeconds))
                Spacer()
                Text(FlashFormat.clock(duration))
            }
            .font(.caption2)
            .foregroundStyle(TextColor.secondary)
            .monospacedDigit()
        }
        .padding(.horizontal, Space.sm)
        .padding(.vertical, Space.xs)
        .modifier(FlashGlassPanel())
    }

    // MARK: 拖动事务
    private func beginScrub() {
        guard !isScrubbing else { return }
        isScrubbing = true
        scrubBase = currentSeconds
        wasPlayingBeforeScrub = !isPaused
        player?.pause()
        showControls = true
        hideTask?.cancel()
        Haptics.prepare()
    }

    private func applyScrub(progress p: Double) {
        let target = min(max(p, 0), 1) * duration
        seek(to: target)
    }

    private func seek(to seconds: Double) {
        let clamped = min(max(seconds, 0), duration)
        currentSeconds = clamped
        progress = duration > 0 ? clamped / duration : 0

        // 棘轮：每跨过 1/60 时长震一下
        let step = Int((clamped / max(duration / 60, 0.01)).rounded())
        if step != lastTickStep {
            lastTickStep = step
            Haptics.tick()
        }

        player?.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    private func endScrub() {
        guard isScrubbing else { return }
        isScrubbing = false
        stallTicks = 0
        if wasPlayingBeforeScrub {
            player?.play()
            isPaused = false
            isBuffering = true
        } else {
            isPaused = true
            isBuffering = false
        }
        scheduleHide()
    }

    // MARK: 识别结果面板
    private func recognizedPanel(_ labels: [String]) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack {
                Text(labels.isEmpty ? "没识别出结果" : "识图结果")
                    .font(.footnote.weight(.semibold))
                Spacer()
                Button {
                    recognized = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(TextColor.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.momRowPress)
                .accessibilityLabel("关闭")
            }
            if !labels.isEmpty {
                Text(labels.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
            }
        }
        .foregroundStyle(.primary)
        .padding(Space.md)
        .frame(maxWidth: 280, alignment: .leading)
        .modifier(FlashGlassCard())
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    // MARK: 按钮
    private var landscapeButton: some View {
        Button {
            OrientationSwitcher.toLandscape()
        } label: {
            FlashLabel(text: "横屏", symbol: Self.landscapeSymbol)
        }
        .buttonStyle(.momRowPress)
    }

    private var portraitButton: some View {
        Button {
            OrientationSwitcher.toPortrait()
        } label: {
            FlashLabel(text: "竖屏", symbol: Self.portraitSymbol, height: 40)
        }
        .buttonStyle(.momRowPress)
    }

    // MARK: 画面
    private func media(fill: Bool) -> some View {
        ZStack {
            // 缩略图始终垫在播放器下方：首帧 readyForDisplay 前先展示已预热的封面，
            // 首帧回调后视频层淡入，不再出现黑屏或占位闪烁。
            if let thumbImage {
                Image(uiImage: thumbImage)
                    .resizable()
                    .aspectRatio(contentMode: fill ? .fill : .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let thumb = item.thumbURL {
                AsyncImage(url: thumb) { phase in
                    if let image = phase.image {
                        if fill {
                            image.resizable().scaledToFill()
                        } else {
                            image.resizable().scaledToFit()
                        }
                    } else {
                        Color.clear
                    }
                }
            }
            if let player {
                PlayerLayerView(player: player, fill: fill) { ready in
                    if playerReady != ready { playerReady = ready }
                }
                .opacity(playerReady ? 1 : 0)
                .animation(Motion.contentFade, value: playerReady)
            }
        }
    }

    // MARK: 交互
    private func toggleControls() {
        showControls.toggle()
        if showControls { scheduleHide() } else { hideTask?.cancel() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard showControls, !isScrubbing else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if !isScrubbing { showControls = false }
            }
        }
    }

    private func togglePlayback() {
        guard let player else { return }
        Haptics.press()
        if isPaused {
            player.play()
            isPaused = false
            isBuffering = true
            stallTicks = 0
        } else {
            player.pause()
            isPaused = true
            isBuffering = false
            stallTicks = 0
        }
    }

    private func refreshProgress() {
        guard let player, !isScrubbing else { return }
        let seconds = player.currentTime().seconds
        if seconds.isFinite {
            currentSeconds = seconds
            progress = duration > 0 ? min(max(seconds / duration, 0), 1) : 0
        }
        monitorPlayback(player)
    }

    /// 每 250ms 检查一次播放器真实状态：
    /// - waitingToPlayAtSpecifiedRate：显示缓冲，超过 4 秒自动重建播放器；
    /// - paused 且不是用户暂停：被系统/音频打断后自动续播；
    /// - failed：立即重建，避免永远停在第一帧。
    private func monitorPlayback(_ player: AVQueuePlayer) {
        guard isActive, UIApplication.shared.applicationState == .active else { return }
        guard !isPaused else {
            if isBuffering { isBuffering = false }
            stallTicks = 0
            return
        }
        if player.status == .failed || player.currentItem?.status == .failed {
            if !isBuffering {
                isBuffering = true
                let reason = player.currentItem?.error?.localizedDescription
                    ?? player.error?.localizedDescription
                    ?? "failed"
                MOMRuntimeLog.log("[Flash] 播放失败 id=\(item.id) host=\(item.videoURL.host ?? "-") error=\(reason)")
            }
            recoverPlayback(reason: "failed")
            return
        }
        switch player.timeControlStatus {
        case .playing:
            if isBuffering || stallTicks > 0 {
                MOMRuntimeLog.log("[Flash] 恢复播放 id=\(item.id) at=\(String(format: "%.2f", currentSeconds))")
            }
            if isBuffering { isBuffering = false }
            stallTicks = 0
        case .waitingToPlayAtSpecifiedRate:
            if !isBuffering {
                isBuffering = true
                let reason = player.reasonForWaitingToPlay?.rawValue ?? "unknown"
                MOMRuntimeLog.log("[Flash] 缓冲等待 id=\(item.id) at=\(String(format: "%.2f", currentSeconds)) reason=\(reason)")
            }
            stallTicks += 1
            if stallTicks >= FlashPlaybackPolicy.stallTickLimit {
                MOMRuntimeLog.log("[Flash] 等待超时 id=\(item.id) host=\(item.videoURL.host ?? "-")")
                recoverPlayback(reason: "waitingTimeout")
            }
        case .paused:
            if isBuffering { isBuffering = false }
            stallTicks = 0
            // 后台切回、音频打断结束或 AVPlayer 被系统暂停时自动续播。
            if player.currentItem?.status == .readyToPlay {
                if duration > 0, currentSeconds >= duration - 0.2 {
                    player.seek(to: .zero)
                }
                player.play()
            }
        @unknown default:
            break
        }
    }

    private func resumeAfterForeground() {
        guard isActive, !isPaused, let player else { return }
        if player.status == .failed || player.currentItem?.status == .failed {
            recoverPlayback(reason: "foregroundFailed")
            return
        }
        stallTicks = 0
        player.play()
        MOMRuntimeLog.log("[Flash] 前台恢复播放 id=\(item.id)")
    }

    private func recoverPlayback(reason: String) {
        guard isActive, !isPaused else { return }
        let now = Date()
        if let last = lastRecoveryAt, now.timeIntervalSince(last) < FlashPlaybackPolicy.recoveryCooldown { return }
        lastRecoveryAt = now
        MOMRuntimeLog.log("[Flash] 重建播放器 id=\(item.id) reason=\(reason)")
        FlashPlaybackCenter.shared.deactivate(player: player, itemID: item.id)
        player?.pause()
        let playback = FlashVideoAssetCache.shared.reload(for: item.videoURL)
        videoAsset = playback.asset
        player = playback.player
        looper = playback.looper
        playerReady = false
        isBuffering = true
        stallTicks = 0
        FlashPlaybackCenter.shared.activate(player: playback.player, itemID: item.id)
        playback.player.isMuted = isMuted
        playback.player.play()
        MOMRuntimeLog.log("[Flash] 重新起播 id=\(item.id) host=\(item.videoURL.host ?? "-")")
    }

    // MARK: 下载 / 识图
    private func startDownload() {
        guard downloadState != .working else { return }
        downloadState = .working
        Haptics.press()
        Task {
            do {
                let destination = try await FlashActions.downloadVideo(item.videoURL, preferredName: item.downloadTitle)
                await MainActor.run {
                    downloadState = .done
                    showToast("已下载到 Downloads：\(destination.lastPathComponent)")
                }
            } catch {
                await MainActor.run {
                    downloadState = .failed
                    showToast(error.localizedDescription)
                }
            }
        }
    }

    private func startRecognize() {
        Haptics.press()
        let currentTime = FlashPlaybackCenter.shared.currentTime(for: item.id) ?? currentSeconds
        Task {
            let labels = await FlashActions.classify(item.videoURL, at: currentTime)
            await MainActor.run {
                recognized = labels
                Haptics.press()
            }
        }
    }

    private func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run { toast = nil }
        }
    }

    // MARK: 符号（带可用性回退，旧系统取不到会静默不画）
    private static let landscapeSymbol = firstAvailableSymbol([
        "rectangle.landscape.rotate", "rectangle.landscape", "arrow.up.left.and.arrow.down.right"
    ])
    private static let portraitSymbol = firstAvailableSymbol([
        "rectangle.portrait.rotate", "rectangle.portrait", "arrow.down.right.and.arrow.up.left"
    ])
    private static let visionSymbol = firstAvailableSymbol([
        "sparkle.magnifyingglass", "magnifyingglass.circle", "magnifyingglass"
    ])

    private static func firstAvailableSymbol(_ names: [String]) -> String {
        for name in names where UIImage(systemName: name) != nil {
            return name
        }
        return "arrow.triangle.2.circlepath"
    }

    // MARK: 播放器生命周期
    private func sync(with active: Bool) {
        if active { start() } else { teardown() }
    }

    private func start() {
        // 直接接管预加载缓存里的 AVQueuePlayer + AVPlayerLooper：
        // 当前条进入前已经 preroll，首帧不再等新建队列和网络握手。
        // 统一用 play() 正常等待缓冲：缓冲不足时由 AVPlayer 自动等待，
        // 避免首帧到达后 rate 卡在 0，画面永远停在第一帧。
        let playback = FlashVideoAssetCache.shared.playback(for: item.videoURL)
        videoAsset = playback.asset
        let queue = playback.player
        if player !== queue {
            playerReady = false
        }
        player = queue
        looper = playback.looper
        FlashPlaybackCenter.shared.activate(player: queue, itemID: item.id)
        queue.isMuted = isMuted
        isPaused = false
        stallTicks = 0
        lastRecoveryAt = nil
        queue.play()
        isBuffering = queue.timeControlStatus != .playing
        MOMRuntimeLog.log("[Flash] 开始播放 id=\(item.id) host=\(item.videoURL.host ?? "-") prewarmed=\(FlashVideoAssetCache.shared.isPrewarmed(item.videoURL))")
    }

    private func teardown() {
        // 滑走只暂停并归还缓存，不销毁播放器与已缓冲首段；回滑/再次进入直接继续。
        player?.pause()
        FlashPlaybackCenter.shared.deactivate(player: player, itemID: item.id)
        FlashVideoAssetCache.shared.pause(item.videoURL)
        player = nil
        looper = nil
        playerReady = false
        isPaused = true
        isBuffering = false
        stallTicks = 0
        lastRecoveryAt = nil
        progress = 0
        currentSeconds = 0
        showControls = false
    }

    /// 读素材真实尺寸，考虑 preferredTransform 的旋转；同 URL 由预加载缓存只探测一次。
    private func loadAspect() async {
        guard !aspectLoaded, !aspectLoading else { return }
        if let cached = FlashVideoAssetCache.shared.storedSize(for: item.videoURL) {
            naturalSize = cached
            aspectLoaded = true
            return
        }
        aspectLoading = true
        defer { aspectLoading = false }

        let asset = videoAsset ?? FlashVideoAssetCache.shared.asset(for: item.videoURL)
        videoAsset = asset
        guard let size = await FlashVideoAssetCache.shared.naturalSize(for: item.videoURL, asset: asset) else { return }
        naturalSize = size
        aspectLoaded = true
    }
}

// MARK: - 收藏（本地）
enum FlashFavorites {
    private static let key = "mom.flash.favorites"

    static func contains(_ id: Int) -> Bool {
        stored.contains(id)
    }

    static func toggle(_ id: Int) {
        var set = stored
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
        UserDefaults.standard.set(Array(set), forKey: key)
    }

    private static var stored: Set<Int> {
        Set((UserDefaults.standard.array(forKey: key) as? [Int]) ?? [])
    }
}

// MARK: - 数字格式
enum FlashFormat {
    static func count(_ value: Int) -> String {
        switch value {
        case ..<1_000:
            return "\(value)"
        case ..<10_000:
            return String(format: "%.1fk", Double(value) / 1_000)
        default:
            return String(format: "%.1fw", Double(value) / 10_000)
        }
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - 静音广播
extension Notification.Name {
    static let flashToggleMute = Notification.Name("mom.flash.toggleMute")
}

// MARK: - 按钮内容（图标 + 文字，强制两者都显示）
private struct FlashLabel: View {
    let text: String
    let symbol: String
    var height: CGFloat = 40

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol)
        }
        .labelStyle(.titleAndIcon)
        .font(.footnote.weight(.medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, Space.md)
        .frame(height: height)
        .modifier(FlashButtonSurface(kind: .capsule))
        .accessibilityLabel(text)
    }
}

// MARK: - 暂停中心播放图标（原生液态玻璃）
/// 暂停时居中显示：iOS 26+ 直接使用 UIKit 原生 `UIButton.Configuration.glass()` 圆片
/// （MOMDesign.MOMNativeGlassButton），72pt 玻璃由系统按真实 bounds 绘制，图标随深浅模式自适应。
/// 该按钮仅作状态指示，不接收触摸，避免遮挡底层手势；旧系统退回
/// ultraThinMaterial / 按深浅模式自适应的不透明圆底。
private struct FlashCenterPlayIndicator: View {
    @ViewBuilder
    var body: some View {
        if #available(iOS 26.0, *) {
            MOMNativeGlassButton(
                symbol: "play.fill",
                accessibilityLabel: "已暂停",
                size: CGSize(width: 72, height: 72),
                iconPointSize: 28,
                iconWeight: .semibold,
                isInteractive: false,
                action: {}
            )
            .frame(width: 72, height: 72)
            .allowsHitTesting(false)
            .accessibilityLabel("已暂停")
        } else {
            Image(systemName: "play.fill")
                .font(.title.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 72, height: 72)
                .modifier(FlashCenterPlaySurface())
                .accessibilityLabel("已暂停")
        }
    }
}

private struct FlashCenterPlaySurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Circle().fill(scheme == .dark ? Color(hex: 0x1B1B20).opacity(0.90) : Color.white.opacity(0.90)))
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
        }
    }
}

// MARK: - 按钮材质
private struct FlashGlassPanel: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
        }
    }
}

private struct FlashGlassCard: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
        }
    }
}