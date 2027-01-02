import SwiftUI
import AVFoundation
import AVKit
import Combine
import UIKit
import MediaPlayer
import UniformTypeIdentifiers
import MOMDesign

/// MOM 公共播放器，5.1 `WMPlayer` 的 SwiftUI 完整移植，也是项目内唯一的独立播放器。
/// 业务模块只提供「第几集 → 播放计划」；画面层、控制层、手势、倍速、网速、
/// 字幕、播放信息、画中画、AirPlay、失败恢复全部由本层接管。
///
/// 与 5.1 WMPlayer 的对应关系：
/// - `WMPlayer+Controls.m` → 顶栏 / 底栏 / 进度条 / 倍速 / 全屏；
/// - `WMPlayer+Gestures.m` → 三分区亮度音量、横滑 seek、双击播放、捏合缩放；
/// - `WMPlayer+Playback.m` → 播放状态机、缓冲计数、网速采样、错误恢复；
/// - `WMPlayer+Timeline.m` → 进度条拖动时间气泡（本地缩略图不依赖业务模块）。
/// 播放画面尺寸模式：适应保留完整画面，铺满裁掉边缘，拉伸改变宽高比。
/// 同一部作品内切集、切换清晰度、进出全屏都沿用当前选择；新建播放器实例恢复“适应”。
public enum MOMPlayerVideoSizeMode: String, CaseIterable, Identifiable, Sendable {
    case fit
    case fill
    case stretch

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fit: return "适应"
        case .fill: return "铺满"
        case .stretch: return "拉伸"
        }
    }

    public var symbol: String {
        switch self {
        case .fit: return "rectangle.arrowtriangle.2.inward"
        case .fill: return "rectangle.arrowtriangle.2.outward"
        case .stretch: return "arrow.up.left.and.arrow.down.right"
        }
    }

    public var gravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .fill: return .resizeAspectFill
        case .stretch: return .resize
        }
    }
}

public struct WMPlayerView: View {
    public let title: String
    public let startEpisode: Int
    public let startTotalEpisodes: Int
    public let autoNext: Bool
    public let autoplay: Bool
    public let showsCloseButton: Bool
    public let closeSymbol: String
    public let resumeAt: Double
    public let privacyMode: Bool

    private let load: (Int) async throws -> MOMPlayerPlan
    private let recover: ((Int) async -> MOMPlayerPlan?)?
    private let failureMapper: ((Error, Int) async -> MOMPlayerFailure)?
    private let onProgress: ((Int, Double) -> Void)?
    private let onFinished: (() -> Void)?
    private let onClose: (() -> Void)?
    /// 仅横竖屏「下拉退出」触发的宿主回调；存在时不再走默认 dismiss，由宿主决定返回转场。
    private let onPullDownClose: (() -> Void)?
    private let onRequestEpisodes: (() -> Void)?
    private let requestedEpisode: Binding<Int?>?
    /// 整部作品内保持画面尺寸；离开当前播放器实例后恢复“适应”。
    @State private var videoSizeMode: MOMPlayerVideoSizeMode

    @Environment(\.dismiss) private var dismiss

    @State private var player = AVPlayer()
    @StateObject private var stats = MOMPlaybackStatsModel()
    @StateObject private var pictureInPicture = WMPlayerPictureInPicture()

    @State private var plan: MOMPlayerPlan?
    @State private var currentEpisode: Int
    @State private var totalEpisodes: Int
    @State private var sourceIndex = 0
    @State private var status: PlayerStatus = .idle
    @State private var failure: MOMPlayerFailure?
    @State private var didRecover = false
    @State private var isHandlingFailure = false

    @State private var controlsVisible = false
    @State private var isPlaying = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isScrubbing = false
    @State private var playbackRate: Float = 1
    @State private var isMuted = false
    @State private var bufferedTime: Double = 0
    @State private var zoomScale: CGFloat = 1
    @State private var pinchStartScale: CGFloat = 1
    @State private var isPinching = false
    @State private var orientationZoomPulse: CGFloat = 1
    @State private var geometryLandscape = false

    @State private var dragAction: DragAction = .none
    @State private var dragStartTime: Double = 0
    @State private var dragStartBrightness: CGFloat = 0
    @State private var dragStartVolume: Float = 0
    @State private var dragPreviewTime: Double?
    @State private var lastHapticTick = -1
    @State private var hud: PlayerHUD?
    /// 统一手势状态机：横滑进度、长按倍速、单击/双击在同一个 DragGesture 内仲裁，
    /// 避免高优先级双击/长按识别器在慢速起滑时抢走触摸导致横滑 seek 偶发失效。
    @State private var gestureTouchStartedAt: Date?
    @State private var gestureLongPressTriggered = false
    @State private var lastTapAt = Date.distantPast
    @State private var lastTapLocation = CGPoint.zero
    @State private var singleTapTask: Task<Void, Never>?

    @State private var isLandscape = false
    @State private var orientationRequested = false
    @State private var originalOrientation: UIInterfaceOrientation?

    @State private var captionTracks: [MOMCaptionTrack] = []
    @State private var selectedCaption: MOMCaptionTrack?
    @State private var renderer: MOMCaptionRenderer?
    @State private var captionText: String?
    @State private var captionOffset: Double = 0

    @State private var showStats = false
    @State private var isAutoSearchingSubtitle = false
    @State private var subtitleSearchTask: Task<Void, Never>?
    @State private var showSubtitleImporter = false
    @State private var showSubtitleMenu = false

    @State private var loadTask: Task<Void, Never>?
    @State private var startupTask: Task<Void, Never>?
    @State private var stallTask: Task<Void, Never>?
    @State private var statsTask: Task<Void, Never>?
    @State private var hideTask: Task<Void, Never>?
    @State private var isHoldingSpeed = false
    @State private var hudTask: Task<Void, Never>?
    @State private var timeObserver: Any?
    @State private var timelineTask: Task<Void, Never>?
    @State private var itemStatusCancellable: AnyCancellable?
    @State private var timeControlCancellable: AnyCancellable?
    @State private var endObserver: NSObjectProtocol?
    @State private var failObserver: NSObjectProtocol?
    @State private var videoOutput: AVPlayerItemVideoOutput?
    @State private var videoHealthTask: Task<Void, Never>?

    @State private var pendingResume: Double?
    @State private var seekGeneration = 0
    /// 用户/起播的真实播放意图：与 AVPlayer 短暂的 .paused / seek 中间态解耦，
    /// 防止 seek 后的迟到 KVO 把自动播放覆盖掉。
    @State private var playbackIntent = false
    @State private var playbackReassertTask: Task<Void, Never>?
    @State private var videoOrientationCancellable: AnyCancellable?
    @State private var videoOrientationTask: Task<Void, Never>?
    @State private var videoOrientationItemID: ObjectIdentifier?
    @State private var orientationManuallyChosen = false
    @State private var startedAt = Date()
    @State private var didMeasureStartup = false
    @State private var startupDuration: Double?
    @State private var showStartupBadge = false
    @State private var lastProgressSave = Date.distantPast
    @State private var bufferingTimes: [Date] = []
    @State private var isWaitingForBuffer = false

    private enum PlayerStatus: Equatable {
        case idle
        case loading
        case ready
        case failed
    }

    private enum DragAction: Equatable {
        case none
        case seek
        case brightness
        case volume
        case dismiss
    }

    private struct PlayerHUD: Equatable {
        let symbol: String
        let text: String
    }

    public init(
        title: String,
        episode: Int = 1,
        totalEpisodes: Int = 1,
        autoNext: Bool = false,
        autoplay: Bool = true,
        showsCloseButton: Bool = true,
        closeSymbol: String = "chevron.left",
        resumeAt: Double = 0,
        privacyMode: Bool = false,
        load: @escaping (Int) async throws -> MOMPlayerPlan,
        recover: ((Int) async -> MOMPlayerPlan?)? = nil,
        failureMapper: ((Error, Int) async -> MOMPlayerFailure)? = nil,
        onProgress: ((Int, Double) -> Void)? = nil,
        onFinished: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        onPullDownClose: (() -> Void)? = nil,
        onRequestEpisodes: (() -> Void)? = nil,
        requestedEpisode: Binding<Int?>? = nil,
        videoSizeMode: MOMPlayerVideoSizeMode = .fit
    ) {
        self.title = title
        self.startEpisode = max(1, episode)
        self.startTotalEpisodes = max(1, totalEpisodes)
        self.autoNext = autoNext
        self.autoplay = autoplay
        self.showsCloseButton = showsCloseButton
        self.closeSymbol = closeSymbol
        self.resumeAt = max(0, resumeAt)
        self.privacyMode = privacyMode
        self.load = load
        self.recover = recover
        self.failureMapper = failureMapper
        self.onProgress = onProgress
        self.onFinished = onFinished
        self.onClose = onClose
        self.onPullDownClose = onPullDownClose
        self.onRequestEpisodes = onRequestEpisodes
        self.requestedEpisode = requestedEpisode
        _videoSizeMode = State(initialValue: videoSizeMode)
        _currentEpisode = State(initialValue: max(1, episode))
        _totalEpisodes = State(initialValue: max(1, totalEpisodes))
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                // 唯一画面层：AVPlayerLayer。没有第二条系统控制栏。
                WMPlayerSurface(
                    player: player,
                    gravity: videoSizeMode.gravity,
                    zoomScale: zoomScale,
                    onLayerReady: { layer in
                        pictureInPicture.attach(layer: layer)
                    }
                )
                .ignoresSafeArea()
                .scaleEffect(orientationZoomPulse)
                .blur(radius: privacyMode ? 30 : 0)
                .animation(Motion.control, value: privacyMode)

                if privacyMode {
                    Color.black.opacity(0.82)
                        .ignoresSafeArea()
                        .overlay {
                            PrivacyGlassLock(size: 52, foreground: .white)
                        }
                        .allowsHitTesting(false)
                }

                gestureSurface(geo)

                captionOverlay(geo)
                bufferingOverlay

                controls(geo)

                // HUD 必须压在控制层之上：否则横屏左右三分区手势的亮度/音量图标
                // 会被中间的播放按钮和上下渐变遮住，看起来像“没有图标提示”。
                if let hud {
                    hudOverlay(hud)
                        .transition(.opacity)
                }

                if let failure {
                    failureOverlay(failure)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .statusBar(hidden: true)
            .onAppear {
                let landscape = geo.size.width > geo.size.height
                geometryLandscape = landscape
                isLandscape = landscape
                configureAudioSession()
                start(episode: startEpisode, resume: resumeAt)
            }
            .onDisappear {
                teardown()
            }
            .onChange(of: requestedEpisode?.wrappedValue) { value in
                guard let episode = value, status != .loading else { return }
                DispatchQueue.main.async {
                    requestedEpisode?.wrappedValue = nil
                    start(episode: episode, resume: 0)
                }
            }
            .onChange(of: geo.size) { size in
                let landscape = size.width > size.height
                if landscape != geometryLandscape {
                    geometryLandscape = landscape
                    playOrientationZoomPulse()
                }
                if landscape != isLandscape {
                    isLandscape = landscape
                    resetZoom()
                    controlsVisible = false
                    hideTask?.cancel()
                }
            }
        }
        .ignoresSafeArea()
        .background(Color.black.ignoresSafeArea())
        .hidesTabBar()
        .sheet(isPresented: $showStats) {
            MOMPlaybackInfoView(model: stats)
        }
        .fileImporter(
            isPresented: $showSubtitleImporter,
            allowedContentTypes: subtitleContentTypes,
            allowsMultipleSelection: false
        ) { result in
            importSubtitle(result)
        }
        .confirmationDialog("字幕", isPresented: $showSubtitleMenu, titleVisibility: .visible) {
            subtitleMenuContent
        } message: {
            Text(isAutoSearchingSubtitle ? "正在按番号搜索中文字幕…" : "按番号自动搜索中文字幕并挂载，或管理本地字幕")
        }
    }

    private var currentSubtitleCode: String {
        plan?.sources[safe: sourceIndex]?.subtitleCode ?? ""
    }

    // MARK: - 画面

    private func captionOverlay(_ geo: GeometryProxy) -> some View {
        Group {
            if let captionText, !captionText.isEmpty {
                Text(captionText)
                    .momScaledFont(17, weight: .semibold)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .shadow(color: .black.opacity(0.9), radius: 3, x: 0, y: 1)
                    .shadow(color: .black.opacity(0.6), radius: 8, x: 0, y: 2)
                    .padding(.horizontal, 24)
                    // 自绘控制层高约 76pt，字幕固定抬到进度条与按钮行上方。
                    .padding(.bottom, max(geo.safeAreaInsets.bottom, 12) + 128)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(Motion.control, value: captionText)
    }

    // MARK: - 手势层

    /// 5.1 `WMPlayer+Gestures` 的 SwiftUI 版本：单指拖动、双指捏合、单击/双击。
    /// 手势层在控制层之下，按钮和进度条仍然优先接管自己的 touch。
    private func gestureSurface(_ geo: GeometryProxy) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        handleUnifiedGestureChanged(value, size: geo.size)
                    }
                    .onEnded { value in
                        handleUnifiedGestureEnded(value, size: geo.size)
                    }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { magnification in
                        guard isLandscape, status == .ready else { return }
                        if !isPinching {
                            isPinching = true
                            pinchStartScale = zoomScale
                            controlsVisible = true
                            hideTask?.cancel()
                        }
                        zoomScale = min(3, max(1, pinchStartScale * magnification))
                    }
                    .onEnded { _ in
                        isPinching = false
                        if zoomScale < 1.05 { zoomScale = 1 }
                        scheduleHide()
                    }
            )
    }

    // MARK: - 控制层（5.1 WMPlayer 控件层布局）

    /// 真实安全区：GeometryReader 外层忽略安全区后 proxy 可能返回 0，
    /// 此时回退到当前前台 key window 的安全区，保证横竖屏刘海/灵动岛与 Home 指示条不被压住。
    private func resolvedSafeInsets(_ geo: GeometryProxy) -> UIEdgeInsets {
        let proxy = geo.safeAreaInsets
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        let windows = scenes.flatMap { $0.windows }
        let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
        let windowInsets = window?.safeAreaInsets ?? .zero
        // 取逐边最大值：全屏忽略安全区时 proxy 可能为 0，横竖屏切换瞬间也可能短暂滞后。
        return UIEdgeInsets(
            top: max(proxy.top, windowInsets.top),
            left: max(proxy.leading, windowInsets.left),
            bottom: max(proxy.bottom, windowInsets.bottom),
            right: max(proxy.trailing, windowInsets.right)
        )
    }

    private func controls(_ geo: GeometryProxy) -> some View {
        let insets = resolvedSafeInsets(geo)
        return ZStack {
            VStack(spacing: 0) {
                topBar(insets: insets)
                Spacer(minLength: 0)
            }

            if zoomScale > 1.02 {
                zoomResetButton
            }

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                if status == .ready || status == .loading || status == .failed {
                    // 贴边规范：左右各自安全区 + 15pt，底部安全区 + 15pt。
                    bottomBar()
                        .padding(.leading, insets.left + 15)
                        .padding(.trailing, insets.right + 15)
                        .padding(.bottom, insets.bottom + 15)
                }
            }
        }
        .background(alignment: .top) {
            LinearGradient(
                colors: [.black.opacity(0.52), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: insets.top + 64)
            .frame(maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
        }
        .background(alignment: .bottom) {
            LinearGradient(
                colors: [.clear, .black.opacity(0.62)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: insets.bottom + 96)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
        }
        .opacity(controlsVisible || status == .failed ? 1 : 0)
        .allowsHitTesting(controlsVisible || status == .failed)
        .animation(Motion.control, value: controlsVisible)
    }

    private func updateVideoSizeMode(_ mode: MOMPlayerVideoSizeMode) {
        guard mode != videoSizeMode else { return }
        videoSizeMode = mode
        controlsVisible = true
        flashHUD(PlayerHUD(symbol: "aspectratio", text: "画面尺寸：\(mode.title)"))
        scheduleHide()
    }

    private var displayTitle: String {
        let base = plan?.title ?? title
        if totalEpisodes > 1 {
            return "\(base) · 第\(currentEpisode)/\(totalEpisodes)集"
        }
        return base
    }

    /// 5.1 WMPlayer 顶栏：左返回 + 单行标题；右侧 播放信息 / 画中画 / AirPlay。
    /// 所有交互按钮统一 44×44pt（HIG 最小点击区域），玻璃外观全部由 UIKit 原生玻璃底座提供。
    private func topBar(insets: UIEdgeInsets) -> some View {
        HStack(spacing: 4) {
            if showsCloseButton {
                playerCircleButton(closeSymbol, label: "返回或退出播放", size: 44) { close() }
            } else {
                Color.clear.frame(width: 44, height: 44)
            }

            Text(displayTitle)
                .momScaledFont(16, weight: .semibold)
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(height: 44, alignment: .leading)

            Spacer(minLength: 4)

            if let onRequestEpisodes {
                playerCircleButton("list.bullet", label: "选集", size: 44) {
                    onRequestEpisodes()
                }
            }

            videoSizeMenu
                .accessibilityLabel("画面尺寸，当前\(videoSizeMode.title)")

            playerCircleButton("info.circle", label: "视频信息", size: 44) {
                showStats = true
            }

            if pictureInPicture.isSupported && pipMode != 0 {
                playerCircleButton(
                    pictureInPicture.isActive ? "pip.fill" : "pip",
                    label: "画中画",
                    size: 44
                ) {
                    if !pictureInPicture.toggle() {
                        flashHUD(PlayerHUD(symbol: "pip", text: "画中画暂不可用"))
                    }
                }
            }

            airPlayButton
        }
        // 贴边规范：左右各自安全区 + 15pt，顶部安全区 + 18pt。
        .padding(.leading, insets.left + 15)
        .padding(.trailing, insets.right + 15)
        .padding(.top, insets.top + 18)
    }

    /// 5.1 WMPlayer 底栏：上进度条；下排左起 播放/暂停、当前时间、/ 总时长、实时网速，
    /// 右侧 静音、字幕、全屏；不渲染系统播放器式中央大按钮。按钮统一 44pt，时间/网速收紧间距防窄屏溢出。
    private func bottomBar() -> some View {
        let displayedTime = dragPreviewTime ?? currentTime
        return VStack(spacing: 0) {
            WMPlayerScrubber(
                value: displayedTime,
                duration: duration,
                buffered: bufferedTime,
                isPreviewing: dragPreviewTime != nil,
                onEditingChanged: { editing in
                    if editing { beginScrub() }
                },
                onChanged: { value in
                    previewScrub(value)
                },
                onEnded: { value in
                    endScrub(value)
                }
            )
            .frame(height: 38)
            .padding(.top, 8)

            HStack(spacing: 0) {
                playerCircleButton(
                    isPlaying ? "pause.fill" : "play.fill",
                    label: isPlaying ? "暂停" : "播放",
                    size: 44
                ) {
                    togglePlayback()
                }

                Text(clock(displayedTime))
                    .momScaledFont(12, weight: .regular)
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.leading, 8)

                Text("/ \(clock(duration))")
                    .momScaledFont(12, weight: .regular)
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.leading, 2)

                Text(stats.speedText)
                    .momScaledFont(12, weight: .regular)
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityLabel("实时网速")
                    .padding(.leading, 8)

                Spacer(minLength: 4)

                playerCircleButton(
                    isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    label: isMuted ? "开启声音" : "静音",
                    size: 44
                ) {
                    toggleMute()
                }

                playerCircleButton(
                    selectedCaption == nil ? "captions.bubble" : "captions.bubble.fill",
                    label: "字幕",
                    size: 44
                ) {
                    hideTask?.cancel()
                    controlsVisible = true
                    showSubtitleMenu = true
                }
                .padding(.leading, 4)

                playerCircleButton(
                    isLandscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    label: isLandscape ? "退出全屏" : "横屏播放",
                    size: 44
                ) {
                    toggleFullscreen()
                }
                .padding(.leading, 4)
            }
            .frame(height: 44)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var subtitleMenuContent: some View {
        Button {
            autoSearchSubtitle()
        } label: {
            Label(isAutoSearchingSubtitle ? "正在搜索字幕…" : "搜索字幕", systemImage: "magnifyingglass")
        }
        .disabled(isAutoSearchingSubtitle)

        Button {
            showSubtitleImporter = true
        } label: {
            Label("导入本地字幕…", systemImage: "folder.badge.plus")
        }

        if !captionTracks.isEmpty {
            Divider()
            ForEach(captionTracks) { track in
                Button {
                    selectCaption(track)
                } label: {
                    if selectedCaption?.path == track.path {
                        Label("\(track.title) · \(track.language)", systemImage: "checkmark")
                    } else {
                        Text("\(track.title) · \(track.language)")
                    }
                }
            }
        }

        Divider()
        Button {
            adjustCaptionOffset(by: 0.5)
        } label: {
            Label("字幕延后 +0.5 秒（当前 \(String(format: "%+.1f", captionOffset)) 秒）", systemImage: "timer")
        }
        Button {
            adjustCaptionOffset(by: -0.5)
        } label: {
            Label("字幕提前 -0.5 秒", systemImage: "timer")
        }
        if abs(captionOffset) > 0.01 {
            Button {
                resetCaptionOffset()
            } label: {
                Label("字幕偏移归零", systemImage: "arrow.counterclockwise")
            }
        }

        Divider()
        Button {
            selectCaption(nil)
        } label: {
            Label("关闭字幕", systemImage: "captions.bubble")
        }

        Button("取消", role: .cancel) {}
    }

    // MARK: - 原生液态玻璃按钮（UIKit 原生玻璃底座，深浅模式统一）
    // 所有按钮版本统一走 MOMDesign.MOMNativeGlassButton / MOMNativeGlassMenuButton /
    // MOMNativeGlassBackdrop：iOS 26+ 使用系统 UIButton.Configuration.glass()，旧系统使用 UIKit
    // 原生模糊材质底座；不再按系统版本在 SwiftUI 材质与 UIKit 玻璃之间分叉。图标为动态
    // UIColor.label（浅色黑、深色白），尺寸统一 44×44pt / 88×44pt（HIG）。

    @ViewBuilder
    private var zoomResetButton: some View {
        MOMNativeGlassButton(
            symbol: "arrow.counterclockwise",
            title: "恢复",
            accessibilityLabel: "恢复",
            size: CGSize(width: 88, height: 44),
            iconPointSize: 15,
            iconWeight: .semibold
        ) {
            resetZoom()
        }
        .frame(width: 88, height: 44)
        .accessibilityLabel("恢复")
    }

    @ViewBuilder
    private var videoSizeMenu: some View {
        MOMNativeGlassMenuButton(
            symbol: "aspectratio",
            accessibilityLabel: "画面尺寸，当前\(videoSizeMode.title)",
            size: CGSize(width: 44, height: 44),
            iconPointSize: 18,
            items: MOMPlayerVideoSizeMode.allCases.map {
                MOMNativeGlassMenuAction(id: $0.id, title: $0.title, symbol: $0.symbol)
            },
            selectedID: videoSizeMode.id
        ) { identifier in
            if let mode = MOMPlayerVideoSizeMode(rawValue: identifier) {
                updateVideoSizeMode(mode)
            }
        }
        .frame(width: 44, height: 44)
    }

    @ViewBuilder
    private var airPlayButton: some View {
        ZStack {
            // 原生 UIKit 玻璃底座；AVRoutePickerView 叠在上层接收触摸。
            MOMNativeGlassBackdrop(symbol: "airplayvideo", iconPointSize: 18)
                .frame(width: 44, height: 44)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            WMAirPlayButton()
                .frame(width: 44, height: 44)
        }
    }

    @ViewBuilder
    private func playerCircleButton(
        _ symbol: String,
        label: String? = nil,
        size: CGFloat = 44,
        action: @escaping () -> Void
    ) -> some View {
        MOMNativeGlassButton(
            symbol: symbol,
            accessibilityLabel: label ?? "",
            size: CGSize(width: size, height: size),
            iconPointSize: 18,
            iconWeight: .semibold
        ) {
            action()
        }
        .frame(width: size, height: size)
        .accessibilityLabel(label ?? "")
    }

    private func failureOverlay(_ failure: MOMPlayerFailure) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .momScaledFont(26, weight: .semibold)
                .foregroundStyle(Brand.accentText)
            Text(failure.title)
                .momScaledFont(17, weight: .semibold)
                .foregroundStyle(.primary)
            Text(failure.message)
                .momScaledFont(13, weight: .regular)
                .foregroundStyle(.primary.opacity(0.78))
                .multilineTextAlignment(.center)
                .lineLimit(4)
            HStack(spacing: 12) {
                if failure.canRetry {
                    Button("重试") { retry() }
                        .buttonStyle(.borderedProminent)
                        .tint(Brand.accentControl)
                }
                if failure.canSwitchLine {
                    Button("切换线路") { switchLine() }
                        .buttonStyle(.bordered)
                        .tint(.white)
                }
            }
            .momScaledFont(14, weight: .semibold)
        }
        .padding(22)
        .frame(maxWidth: 340)
        .modifier(MOMGlassPanel())
        .padding(24)
    }

    private func hudOverlay(_ hud: PlayerHUD) -> some View {
        HStack(spacing: 8) {
            Image(systemName: hud.symbol)
                .momScaledFont(15, weight: .semibold)
            Text(hud.text)
                .momScaledFont(13, weight: .semibold)
                .monospacedDigit()
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .modifier(MOMGlassCapsule())
        .allowsHitTesting(false)
    }

    // MARK: - 生命周期

    private var subtitleKey: String {
        if let source = plan?.sources[safe: sourceIndex], !source.subtitleCode.isEmpty {
            return source.subtitleCode
        }
        return plan?.title ?? title
    }

    /// 点击「搜索字幕」后不弹搜索页：按番号直接搜两源，优先简体/繁体中文，下载并默认挂载。
    private func autoSearchSubtitle() {
        guard !isAutoSearchingSubtitle else { return }
        let onlineEnabled = (UserDefaults.standard.object(forKey: "PeachSubtitleSearchEnabledKey") as? Bool) ?? true
        guard onlineEnabled else {
            flashHUD(PlayerHUD(symbol: "captions.bubble", text: "在线字幕已在设置中关闭"))
            return
        }
        isAutoSearchingSubtitle = true
        let source = plan?.sources[safe: sourceIndex]
        let code = currentSubtitleCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = source?.subtitleTitle ?? plan?.title ?? title
        let videoKey = subtitleKey
        let localVideoPath = source?.localVideoPath
        flashHUD(PlayerHUD(symbol: "captions.bubble", text: "正在搜索中文字幕…"))
        subtitleSearchTask?.cancel()
        subtitleSearchTask = Task {
            let candidates = await MOMSubtitleService.shared.search(code: code, title: fallbackTitle)
            guard !Task.isCancelled else { return }
            let chinese = candidates.filter { $0.languagePriority >= 3 }
            let unlabeled = candidates.filter { $0.languagePriority < 3 }
            guard !chinese.isEmpty || !unlabeled.isEmpty else {
                await MainActor.run {
                    isAutoSearchingSubtitle = false
                    flashHUD(PlayerHUD(symbol: "captions.bubble", text: "未找到中文字幕"))
                }
                return
            }
            var lastError: Error?
            var matchedChinese = false
            // 优先已标注中文的候选；未标注语言的候选下载后做内容级中文校验，避免挂载纯日文/韩文字幕。
            for candidate in chinese + unlabeled {
                if Task.isCancelled { return }
                do {
                    let text = try await MOMSubtitleService.shared.download(candidate)
                    if candidate.languagePriority < 3, !MOMSubtitleService.containsChineseText(text) {
                        continue
                    }
                    matchedChinese = true
                    let track = try MOMCaptionStore.shared.saveSubtitle(
                        text: text,
                        fileName: candidate.fileName,
                        videoKey: videoKey
                    )
                    if Task.isCancelled { return }
                    await MainActor.run {
                        captionTracks = MOMCaptionStore.shared.tracks(
                            videoKey: videoKey,
                            localVideoPath: localVideoPath
                        )
                        selectCaption(track)
                        isAutoSearchingSubtitle = false
                        flashHUD(PlayerHUD(symbol: "captions.bubble.fill", text: "已挂载\(track.language)字幕"))
                    }
                    return
                } catch {
                    lastError = error
                }
            }
            await MainActor.run {
                isAutoSearchingSubtitle = false
                let reason: String
                if matchedChinese {
                    reason = "中文字幕保存失败"
                } else if lastError?.localizedDescription.isEmpty == false {
                    reason = "中文字幕下载失败"
                } else {
                    reason = "未找到可用的中文字幕"
                }
                flashHUD(PlayerHUD(symbol: "exclamationmark.triangle", text: reason))
            }
        }
    }

    private func start(episode: Int, resume: Double) {
        loadTask?.cancel()
        playbackReassertTask?.cancel()
        playbackReassertTask = nil
        playbackIntent = false
        player.pause()
        isPlaying = false
        loadTask = Task { @MainActor in
            status = .loading
            failure = nil
            do {
                let loaded = try await load(episode)
                guard !Task.isCancelled else { return }
                guard !loaded.sources.isEmpty else {
                    throw NSError(domain: "MOM.Player", code: 422, userInfo: [
                        NSLocalizedDescriptionKey: "这条内容没有可播放的视频地址"
                    ])
                }
                plan = loaded
                currentEpisode = loaded.episode
                totalEpisodes = max(loaded.totalEpisodes, 1)
                sourceIndex = 0
                didRecover = false
                pendingResume = resume
                startedAt = Date()
                didMeasureStartup = false
                startupDuration = nil
                loadSource(loaded.sources[0])
            } catch {
                guard !Task.isCancelled else { return }
                if let recover, !didRecover {
                    didRecover = true
                    if let recovered = await recover(episode), !recovered.sources.isEmpty {
                        guard !Task.isCancelled else { return }
                        plan = recovered
                        currentEpisode = recovered.episode
                        totalEpisodes = max(recovered.totalEpisodes, 1)
                        sourceIndex = 0
                        pendingResume = resume
                        loadSource(recovered.sources[0])
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                let mapped = await mapFailure(error, status: 0)
                guard !Task.isCancelled else { return }
                failure = mapped
                status = .failed
                controlsVisible = true
            }
        }
    }

    private func loadSource(_ source: MOMPlayerSource) {
        MOMPlayerLog.write("载入线路 label=\(source.label) url=\(source.url.absoluteString)")
        itemStatusCancellable?.cancel()
        timeControlCancellable?.cancel()
        videoOrientationCancellable?.cancel()
        videoOrientationCancellable = nil
        videoOrientationTask?.cancel()
        videoOrientationTask = nil
        videoOrientationItemID = nil
        orientationManuallyChosen = false
        removeItemObservers()

        let asset: AVAsset
        if let assetBuilder = source.assetBuilder {
            asset = assetBuilder()
        } else if source.headers.isEmpty {
            asset = AVURLAsset(url: source.url)
        } else {
            asset = AVURLAsset(url: source.url, options: ["AVURLAssetHTTPHeaderFieldsKey": source.headers])
        }
        let item = AVPlayerItem(asset: asset)
        // 起播优先：先解出首帧再继续补缓冲。One 的直链与 5.1 fastStart 对齐，
        // 前向缓冲门槛压到 0.5 秒；黄果 HLS 保持 1.5 秒，避免首片未到就空转。
        item.preferredForwardBufferDuration = source.fastStart ? 0.5 : 1.5
        applyQualityCap(to: item)
        pictureInPicture.setAutoStart(pipMode == 2)

        let needsVideoHealth = source.inspectVideoCompatibility
            || source.fastStart
            || (source.label.contains("115") && source.url.pathExtension.lowercased() == "mp4")
        if needsVideoHealth {
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ])
            item.add(output)
            videoOutput = output
        } else {
            videoOutput = nil
        }

        player.automaticallyWaitsToMinimizeStalling = false
        player.isMuted = isMuted
        player.replaceCurrentItem(with: item)
        seekGeneration &+= 1
        isPlaying = false
        currentTime = 0
        duration = 0
        bufferedTime = 0
        captionText = nil
        bufferingTimes.removeAll()
        zoomScale = 1
        controlsVisible = false
        isWaitingForBuffer = false
        stallTask?.cancel()
        stallTask = nil
        hideTask?.cancel()

        observe(item: item, source: source)
        startTimelineClock()
        prepareSubtitles(for: source)

        playbackReassertTask?.cancel()
        playbackReassertTask = nil
        playbackIntent = autoplay
        if autoplay {
            player.play()
            player.rate = playbackRate
            isPlaying = true
        }
        startStartupWatchdog()
        scheduleHide()
    }

    private func observe(item: AVPlayerItem, source: MOMPlayerSource) {
        itemStatusCancellable = item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { newStatus in
                switch newStatus {
                case .readyToPlay:
                    status = .ready
                    let readyDuration = resolvedDuration(for: item)
                    if readyDuration > 0 { duration = readyDuration }
                    if let resume = pendingResume, resume > 1 {
                        pendingResume = nil
                        seek(to: resume, resumePlayback: autoplay)
                    } else {
                        pendingResume = nil
                        if autoplay {
                            beginPlayback()
                        }
                    }
                    startStatsTimer()
                    startVideoHealthCheckIfNeeded(item: item, source: source)
                    followVideoOrientation(item)
                    scheduleHide()
                case .failed:
                    handleFailure(item.error ?? NSError(domain: "MOM.Player", code: -1, userInfo: [
                        NSLocalizedDescriptionKey: "视频加载失败"
                    ]), status: errorStatus(for: item))
                default:
                    break
                }
            }

        // presentationSize 在 readyToPlay 时可能仍为 zero（HLS/自定义资源更明显），
        // 用 KVO 等到真实宽高出现后再判断横/竖屏。
        videoOrientationCancellable = item.publisher(for: \.presentationSize)
            .receive(on: DispatchQueue.main)
            .sink { size in
                guard player.currentItem === item else { return }
                applyVideoOrientationIfNeeded(for: item, size: size)
            }

        timeControlCancellable = player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { control in
                switch control {
                case .playing:
                    isPlaying = true
                    isWaitingForBuffer = false
                    stallTask?.cancel()
                    stallTask = nil
                    playbackReassertTask?.cancel()
                    playbackReassertTask = nil
                    // 起播耗时只在 AVPlayer 真正进入 playing 时记一次；
                    // readyToPlay 只代表播放列表已就绪，不代表已出画面。
                    measureStartupIfNeeded()
                    scheduleHide()
                case .paused:
                    isPlaying = false
                    isWaitingForBuffer = false
                    stallTask?.cancel()
                    stallTask = nil
                    hideTask?.cancel()
                case .waitingToPlayAtSpecifiedRate:
                    isPlaying = false
                    // KVO 会对同一次等待重复发值；只在“进入等待”的第一帧计数，
                    // 否则慢网下三次回调就会误判成三次独立缓冲。
                    if !isWaitingForBuffer {
                        isWaitingForBuffer = true
                        recordBuffering()
                    }
                    startStallWatchdog()
                @unknown default:
                    break
                }
            }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { _ in
            handlePlaybackEnd()
        }

        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { notification in
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                ?? NSError(domain: "MOM.Player", code: -2, userInfo: [NSLocalizedDescriptionKey: "播放中断"])
            handleFailure(error, status: errorStatus(for: item))
        }

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
            queue: .main
        ) { _ in
            updateTimelineFromPlayer()
        }
    }

    // MARK: - 时间轴同步（进度条 / 总时长 / 缓冲）

    /// 从 AVPlayerItem / AVAsset / seekable range 依次解析总时长：
    /// 部分 HLS / 自定义资源加载器在 readyToPlay 当刻 duration 仍是 indefinite（NaN），
    /// 旧实现直接把 NaN 赋给 duration，导致进度条永远 0 且拖动被 `guard duration > 0` 拦截；
    /// 这里只接受有限正数，并保留后续随时刷新的能力。
    private func resolvedDuration(for item: AVPlayerItem? = nil) -> Double {
        guard let target = item ?? player.currentItem else { return 0 }
        let itemDuration = target.duration.seconds
        if itemDuration.isFinite, itemDuration > 0 { return itemDuration }
        let assetDuration = target.asset.duration.seconds
        if assetDuration.isFinite, assetDuration > 0 { return assetDuration }
        if let range = target.seekableTimeRanges.last?.timeRangeValue {
            let end = range.start.seconds + range.duration.seconds
            if end.isFinite, end > 0 { return end }
        }
        if duration.isFinite, duration > 0 { return duration }
        return 0
    }

    /// 10Hz 主动轮询播放时间，不依赖单一路径的 periodic observer 回调：
    /// 即使系统回调偶发缺失，进度条也会跟随播放推进并支持手势/拖动。
    private func startTimelineClock() {
        timelineTask?.cancel()
        timelineTask = Task { @MainActor in
            while !Task.isCancelled {
                updateTimelineFromPlayer()
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    private func updateTimelineFromPlayer() {
        guard let item = player.currentItem else { return }
        let total = resolvedDuration(for: item)
        if total > 0, abs(total - duration) > 0.01 {
            duration = total
        }
        if !isScrubbing {
            let seconds = player.currentTime().seconds
            if seconds.isFinite, abs(seconds - currentTime) > 0.001 {
                currentTime = max(0, seconds)
                updateCaption(at: currentTime)
            }
        }
        let loadedEnd = item.loadedTimeRanges
            .map { $0.timeRangeValue }
            .map { $0.start.seconds + $0.duration.seconds }
            .max() ?? 0
        if loadedEnd.isFinite {
            let clamped = max(0, loadedEnd)
            if abs(clamped - bufferedTime) > 0.01 {
                bufferedTime = clamped
            }
        }
        if Date().timeIntervalSince(lastProgressSave) >= 5 {
            lastProgressSave = Date()
            onProgress?(currentEpisode, currentTime)
        }
    }

    private func teardown() {
        playbackIntent = false
        playbackReassertTask?.cancel()
        playbackReassertTask = nil
        videoOrientationCancellable?.cancel()
        videoOrientationCancellable = nil
        videoOrientationTask?.cancel()
        videoOrientationTask = nil
        subtitleSearchTask?.cancel()
        subtitleSearchTask = nil
        isAutoSearchingSubtitle = false
        loadTask?.cancel()
        startupTask?.cancel()
        stallTask?.cancel()
        statsTask?.cancel()
        hideTask?.cancel()
        hudTask?.cancel()
        singleTapTask?.cancel()
        singleTapTask = nil
        saveProgress()
        itemStatusCancellable?.cancel()
        timeControlCancellable?.cancel()
        removeItemObservers()
        player.pause()
        player.replaceCurrentItem(with: nil)
        pictureInPicture.stop()
        stats.reset()
        restoreOrientationIfNeeded()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func removeItemObservers() {
        timelineTask?.cancel()
        timelineTask = nil
        videoHealthTask?.cancel()
        videoHealthTask = nil
        if let output = videoOutput {
            player.currentItem?.remove(output)
            videoOutput = nil
        }
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failObserver {
            NotificationCenter.default.removeObserver(failObserver)
            self.failObserver = nil
        }
    }

    // MARK: - 缓冲与控制层

    @ViewBuilder
    private var bufferingOverlay: some View {
        if status == .loading || (status == .ready && isWaitingForBuffer) {
            // 5.1 WMPlayer 的居中白色小菊花，不叠加文字面板。
            ProgressView()
                .progressViewStyle(.circular)
                .tint(.white)
                .scaleEffect(1.2)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    private func toggleControls() {
        withAnimation(Motion.control) {
            controlsVisible.toggle()
        }
        if controlsVisible {
            scheduleHide()
        } else {
            hideTask?.cancel()
        }
    }

    private func beginScrub() {
        isScrubbing = true
        controlsVisible = true
        hideTask?.cancel()
    }

    private func previewScrub(_ value: Double) {
        currentTime = min(max(0, value), max(duration, 0))
        updateCaption(at: currentTime)
    }

    private func endScrub(_ value: Double) {
        isScrubbing = false
        seek(to: value)
        scheduleHide()
    }

    private func resetZoom() {
        withAnimation(Motion.standard) {
            zoomScale = 1
        }
    }

    // MARK: - 播放控制

    private func togglePlayback() {
        guard status == .ready else { return }
        // playbackIntent 记录真实播放意图：缓冲等待时 isPlaying 为 false，
        // 但用户看到的是播放中的缓冲界面，此时点按钮应当暂停。
        let wantsPause = playbackIntent || isPlaying || player.timeControlStatus == .playing || player.rate > 0
        if wantsPause {
            seekGeneration &+= 1
            playbackIntent = false
            playbackReassertTask?.cancel()
            playbackReassertTask = nil
            player.pause()
            isPlaying = false
            flashHUD(PlayerHUD(symbol: "pause.fill", text: "暂停"))
        } else {
            let rate = playbackRate > 0 ? playbackRate : 1
            playbackIntent = true
            player.play()
            player.rate = rate
            isPlaying = true
            if !controlsVisible {
                withAnimation(Motion.control) {
                    controlsVisible = true
                }
            }
            flashHUD(PlayerHUD(symbol: "play.fill", text: "播放"))
            scheduleHide()
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func toggleMute() {
        isMuted.toggle()
        player.isMuted = isMuted
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        flashHUD(PlayerHUD(
            symbol: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
            text: isMuted ? "静音" : "声音已开启"
        ))
    }

    private func setRate(_ rate: Float) {
        playbackRate = rate
        if player.timeControlStatus == .playing {
            player.rate = rate
        }
        UISelectionFeedbackGenerator().selectionChanged()
        flashHUD(PlayerHUD(symbol: "speedometer", text: String(format: "%.2gx", rate)))
    }

    private func seek(by delta: Double) {
        guard resolvedDuration() > 0 else { return }
        seek(to: currentTime + delta)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        flashHUD(PlayerHUD(symbol: delta < 0 ? "gobackward.10" : "goforward.10", text: "\(Int(abs(delta))) 秒"))
    }

    private func beginPlayback() {
        guard status == .ready, player.currentItem != nil else { return }
        let rate = playbackRate > 0 ? playbackRate : 1
        playbackIntent = true
        player.playImmediately(atRate: rate)
        player.rate = rate
        isPlaying = true
        scheduleHide()
        schedulePlaybackReassert()
    }

    /// 用户快进 / 点击进度条 / 拖动进度条后，seek 完成时恢复播放。
    /// `resumePlayback` 为 false 时仅用于起播前的历史续播定位（不改变 autoplay 语义）。
    private func seek(to seconds: Double, resumePlayback: Bool = true) {
        guard let item = player.currentItem else { return }
        let total = resolvedDuration(for: item)
        guard total > 0 else { return }
        // 拖到最右端时停在片尾前 0.1s，避免 seek 到精确 duration 直接触发播放结束。
        let target = min(max(0, seconds), max(0, total - 0.1))
        let rate = playbackRate > 0 ? playbackRate : 1
        if resumePlayback {
            playbackIntent = true
        }
        seekGeneration &+= 1
        let generation = seekGeneration
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: CMTime(seconds: 0.1, preferredTimescale: 600),
            toleranceAfter: CMTime(seconds: 0.1, preferredTimescale: 600)
        ) { [weak player] _ in
            DispatchQueue.main.async {
                guard generation == seekGeneration,
                      status == .ready,
                      let player,
                      player.currentItem != nil else { return }
                currentTime = target
                updateCaption(at: target)
                onProgress?(currentEpisode, target)
                if resumePlayback {
                    // 只要仍是最新一次 seek 就拉起播放，不依赖 finished：
                    // HLS/分段源偶发 finished=false 会让原实现停在暂停态，必须再点播放。
                    resumePlaybackAfterSeek(generation: generation, rate: rate)
                }
            }
        }
        currentTime = target
        updateCaption(at: target)
        onProgress?(currentEpisode, target)
    }

    private func resumePlaybackAfterSeek(generation: Int, rate: Float) {
        guard generation == seekGeneration,
              playbackIntent,
              status == .ready,
              player.currentItem != nil else { return }
        let effectiveRate = rate > 0 ? rate : 1
        player.playImmediately(atRate: effectiveRate)
        player.rate = effectiveRate
        isPlaying = true
        scheduleHide()
        playbackReassertTask?.cancel()
        playbackReassertTask = Task { @MainActor in
            // seek 完成后 AVPlayer 可能迟到地发一次 .paused KVO；
            // 120ms 后复核，仍在暂停态则再次拉起播放。
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled,
                  generation == seekGeneration,
                  playbackIntent,
                  status == .ready,
                  player.currentItem != nil,
                  !isScrubbing else { return }
            guard player.timeControlStatus == .paused
                || (player.rate == 0 && player.timeControlStatus != .waitingToPlayAtSpecifiedRate) else { return }
            let seconds = player.currentTime().seconds
            let total = player.currentItem?.duration.seconds ?? duration
            if total.isFinite, total > 0, seconds.isFinite, seconds >= total - 0.2 { return }
            player.playImmediately(atRate: effectiveRate)
            player.rate = effectiveRate
            isPlaying = true
            scheduleHide()
        }
    }

    private func schedulePlaybackReassert() {
        guard playbackIntent, status == .ready, player.currentItem != nil else { return }
        playbackReassertTask?.cancel()
        playbackReassertTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled,
                  playbackIntent,
                  status == .ready,
                  player.currentItem != nil,
                  !isScrubbing,
                  player.timeControlStatus == .paused else { return }
            let seconds = player.currentTime().seconds
            let total = player.currentItem?.duration.seconds ?? duration
            if total.isFinite, total > 0, seconds.isFinite, seconds >= total - 0.2 { return }
            let rate = playbackRate > 0 ? playbackRate : 1
            player.playImmediately(atRate: rate)
            player.rate = rate
            isPlaying = true
            scheduleHide()
        }
    }

    private func saveProgress(finished: Bool = false) {
        let total = player.currentItem?.duration.seconds ?? duration
        let current = player.currentTime().seconds
        guard current.isFinite, current >= 0 else { return }
        let value = (finished || (total.isFinite && total > 0 && current >= total - 1)) ? 0 : current
        onProgress?(currentEpisode, value)
    }

    private func handlePlaybackEnd() {
        saveProgress(finished: true)
        playbackIntent = false
        playbackReassertTask?.cancel()
        playbackReassertTask = nil
        let mode = UserDefaults.standard.integer(forKey: "PeachAfterPlaybackMode")
        switch mode {
        case 1:
            playbackIntent = true
            player.seek(to: .zero)
            player.play()
            player.rate = playbackRate
            isPlaying = true
        case 2:
            if currentEpisode < totalEpisodes {
                start(episode: currentEpisode + 1, resume: 0)
            } else {
                finishPlayback()
            }
        case 3:
            // MOM 播放器当前没有单集列表队列；列表模式无下一条时保持停止并通知宿主。
            finishPlayback()
        case 4:
            onFinished?()
            close()
        default:
            if autoNext, currentEpisode < totalEpisodes {
                start(episode: currentEpisode + 1, resume: 0)
            } else {
                finishPlayback()
            }
        }
    }

    private func finishPlayback() {
        playbackIntent = false
        playbackReassertTask?.cancel()
        playbackReassertTask = nil
        isPlaying = false
        controlsVisible = true
        onFinished?()
    }

    private var pipMode: Int {
        UserDefaults.standard.integer(forKey: "PeachPictureInPictureMode")
    }

    /// 对齐 Peach 的解码能力预检思路：先探测视频轨编码/Profile，再在起播后采样解码帧。
    /// iOS AVPlayer 遇到 H.264 High 10 / High 4:4:4 / AV1 / VP9 / 杜比视界等编码时会出现
    /// 音频与进度正常但画面全黑；检测到后抛 415，只在同一播放源内切换下一条线路，
    /// 没有同源备选线路时明确报错，绝不跨源切到内置线路。
    private func startVideoHealthCheckIfNeeded(item: AVPlayerItem, source: MOMPlayerSource) {
        guard videoOutput != nil else { return }
        videoHealthTask?.cancel()
        let label = source.label
        let asset = item.asset
        videoHealthTask = Task { @MainActor in
            if #available(iOS 16.0, *) {
                if let inspection = await MOMVideoCompatibility.inspect(asset: asset) {
                    MOMPlayerLog.write("视频轨 \(inspection.summary) label=\(label)")
                    if let reason = inspection.unsupportedReason, !isHandlingFailure {
                        let sameSourceNext = sourceIndex + 1 < (plan?.sources.count ?? 0)
                        MOMPlayerLog.write("视频编码不兼容 codec=\(inspection.codec) profile=\(inspection.profile) 同源备选=\(sameSourceNext) label=\(label)")
                        handleFailure(NSError(domain: "MOM.Player", code: 415, userInfo: [
                            NSLocalizedDescriptionKey: sameSourceNext
                                ? "视频编码不兼容（\(reason)），正在切换同源线路"
                                : "视频编码不兼容（\(reason)）"
                        ]), status: 0)
                        return
                    }
                }
            }
            guard !Task.isCancelled, status == .ready, player.currentItem === item, let output = videoOutput else { return }
            var noFrameTicks = 0
            var darkTicks = 0
            var lastTime = item.currentTime().seconds
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, status == .ready, player.currentItem === item, videoOutput === output else { return }
                guard player.timeControlStatus == .playing else { continue }
                ticks += 1
                if ticks > 40 { return }
                let now = item.currentTime().seconds
                let advancing = now.isFinite && now - lastTime > 0.15
                if now.isFinite { lastTime = now }
                guard now.isFinite, now > 1.0 else { continue }
                let itemTime = item.currentTime()
                var sawBuffer = false
                if output.hasNewPixelBuffer(forItemTime: itemTime),
                   let pixelBuffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
                    sawBuffer = true
                    if let luma = MOMVideoCompatibility.luminance(pixelBuffer) {
                        if luma.mean < 5.0 && luma.maximum < 20 {
                            darkTicks += 1
                        } else {
                            darkTicks = 0
                        }
                        if darkTicks >= 12 {
                            let sameSourceNext = sourceIndex + 1 < (plan?.sources.count ?? 0)
                            MOMPlayerLog.write("画面全黑检测 mean=\(String(format: "%.1f", luma.mean)) 同源备选=\(sameSourceNext) label=\(label)")
                            handleFailure(NSError(domain: "MOM.Player", code: 415, userInfo: [
                                NSLocalizedDescriptionKey: sameSourceNext
                                    ? "视频画面全黑，正在切换同源线路"
                                    : "视频画面全黑，当前播放源没有其它可用线路"
                            ]), status: 0)
                            return
                        }
                    }
                }
                if sawBuffer {
                    noFrameTicks = 0
                } else if advancing {
                    noFrameTicks += 1
                    if noFrameTicks >= 8 {
                        let sameSourceNext = sourceIndex + 1 < (plan?.sources.count ?? 0)
                        MOMPlayerLog.write("视频轨无画面检测 持续\(noFrameTicks / 2)秒 同源备选=\(sameSourceNext) label=\(label)")
                        handleFailure(NSError(domain: "MOM.Player", code: 415, userInfo: [
                            NSLocalizedDescriptionKey: sameSourceNext
                                ? "视频轨无画面，正在切换同源线路"
                                : "视频轨无画面，当前播放源没有其它可用线路"
                        ]), status: 0)
                        return
                    }
                } else {
                    noFrameTicks = 0
                }
            }
        }
    }

    private func applyQualityCap(to item: AVPlayerItem) {
        switch UserDefaults.standard.integer(forKey: "PeachQualityCap") {
        case 1:
            item.preferredMaximumResolution = CGSize(width: 1920, height: 1080)
            item.preferredPeakBitRate = 6_000_000
        case 2:
            item.preferredMaximumResolution = CGSize(width: 1280, height: 720)
            item.preferredPeakBitRate = 3_000_000
        case 3:
            item.preferredMaximumResolution = CGSize(width: 854, height: 480)
            item.preferredPeakBitRate = 1_500_000
        case 4:
            item.preferredMaximumResolution = CGSize(width: 640, height: 360)
            item.preferredPeakBitRate = 800_000
        default:
            break
        }
    }

    private func handleHoldSpeed(_ pressing: Bool) {
        let rate = UserDefaults.standard.double(forKey: "PeachHoldSpeedRate")
        guard rate > 0, status == .ready else { return }
        if pressing {
            guard !isHoldingSpeed else { return }
            isHoldingSpeed = true
            player.rate = Float(rate)
            flashHUD(PlayerHUD(symbol: "forward.fill", text: "长按倍速 \(String(format: "%.1f", rate))×"))
        } else if isHoldingSpeed {
            isHoldingSpeed = false
            if isPlaying { player.rate = Float(playbackRate) }
            settleHUD()
        }
    }

    private func close(viaPullDown: Bool = false) {
        saveProgress()
        teardown()
        if viaPullDown, let onPullDownClose {
            onPullDownClose()
            return
        }
        if let onClose { onClose() } else { dismiss() }
    }

    private func retry() {
        didRecover = false
        start(episode: currentEpisode, resume: currentTime)
    }

    private func switchLine() {
        recoverLine()
    }

    private func handleFailure(_ error: Error, status httpStatus: Int) {
        let ns = error as NSError
        MOMPlayerLog.write("线路失败 domain=\(ns.domain) code=\(ns.code) http=\(httpStatus) url=\(plan?.sources[safe: sourceIndex]?.url.absoluteString ?? "-")")
        guard !isHandlingFailure else { return }
        if let currentPlan = plan, sourceIndex + 1 < currentPlan.sources.count {
            let resume = currentTime
            sourceIndex += 1
            pendingResume = resume > 1 ? resume : nil
            loadSource(currentPlan.sources[sourceIndex])
            return
        }
        if recover != nil, !didRecover {
            recoverLine()
            return
        }
        isHandlingFailure = true
        playbackIntent = false
        playbackReassertTask?.cancel()
        playbackReassertTask = nil
        Task { @MainActor in
            let mapped = await mapFailure(error, status: httpStatus)
            failure = mapped
            status = .failed
            controlsVisible = true
            isHandlingFailure = false
        }
    }

    private func recoverLine() {
        guard let recover, !isHandlingFailure else { return }
        isHandlingFailure = true
        didRecover = true
        Task { @MainActor in
            let recovered = await recover(currentEpisode)
            guard !Task.isCancelled else { return }
            if let recovered, !recovered.sources.isEmpty {
                plan = recovered
                currentEpisode = recovered.episode
                totalEpisodes = max(recovered.totalEpisodes, 1)
                sourceIndex = 0
                failure = nil
                status = .loading
                pendingResume = currentTime
                loadSource(recovered.sources[0])
            } else {
                let mapped = await mapFailure(
                    NSError(domain: "MOM.Player", code: 503, userInfo: [NSLocalizedDescriptionKey: "线路恢复失败"]),
                    status: 0
                )
                failure = mapped
                status = .failed
                controlsVisible = true
            }
            isHandlingFailure = false
        }
    }

    private func mapFailure(_ error: Error, status: Int) async -> MOMPlayerFailure {
        if let failureMapper {
            return await failureMapper(error, status)
        }
        return MOMPlayerFailure.generic(error, status: status)
    }

    // MARK: - 手势

    /// SwiftUI 手势层；拖动、长按倍速、单击/双击统一在 DragGesture(minimumDistance: 0) 内仲裁。
    private func handleUnifiedGestureChanged(_ value: DragGesture.Value, size: CGSize) {
        guard !isPinching, status == .ready else { return }
        if gestureTouchStartedAt == nil {
            gestureTouchStartedAt = Date()
            gestureLongPressTriggered = false
        }
        if gestureLongPressTriggered { return }
        let distance = hypot(value.translation.width, value.translation.height)
        if dragAction == .none {
            if distance < 10 {
                if let startedAt = gestureTouchStartedAt,
                   Date().timeIntervalSince(startedAt) >= 0.35,
                   UserDefaults.standard.double(forKey: "PeachHoldSpeedRate") > 0 {
                    gestureLongPressTriggered = true
                    handleHoldSpeed(true)
                }
                return
            }
            // 已确认为拖动：取消尚未触发的单击/双击候选，避免抬手误切控制层。
            singleTapTask?.cancel()
            singleTapTask = nil
            lastTapAt = .distantPast
        }
        handlePanChanged(translation: value.translation, startLocation: value.startLocation, size: size)
    }

    private func handleUnifiedGestureEnded(_ value: DragGesture.Value, size: CGSize) {
        let startedAt = gestureTouchStartedAt
        let wasLongPress = gestureLongPressTriggered
        let action = dragAction
        gestureTouchStartedAt = nil
        gestureLongPressTriggered = false
        guard !isPinching else {
            handleHoldSpeed(false)
            dragAction = .none
            dragPreviewTime = nil
            return
        }
        if wasLongPress {
            handleHoldSpeed(false)
            return
        }
        if action != .none {
            handlePanEnded(translation: value.translation, size: size)
            return
        }
        guard status == .ready,
              let startedAt,
              Date().timeIntervalSince(startedAt) <= 0.45,
              hypot(value.translation.width, value.translation.height) < 10 else { return }
        let now = Date()
        let isSameSpot = hypot(value.location.x - lastTapLocation.x, value.location.y - lastTapLocation.y) <= 44
        if now.timeIntervalSince(lastTapAt) <= 0.32, isSameSpot {
            singleTapTask?.cancel()
            singleTapTask = nil
            lastTapAt = .distantPast
            togglePlayback()
        } else {
            lastTapAt = now
            lastTapLocation = value.location
            singleTapTask?.cancel()
            singleTapTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 280_000_000)
                guard !Task.isCancelled else { return }
                toggleControls()
            }
        }
    }

    private func handlePanChanged(translation: CGSize, startLocation: CGPoint, size: CGSize) {
        guard status == .ready else { return }
        let dx = translation.width
        let dy = translation.height

        if dragAction == .none {
            hudTask?.cancel()
            if abs(dx) > 12, abs(dx) > abs(dy) * 1.15 {
                dragAction = .seek
                dragStartTime = player.currentTime().seconds
                if !dragStartTime.isFinite { dragStartTime = 0 }
                lastHapticTick = -1
                controlsVisible = true
            } else if abs(dy) > 12, abs(dy) > abs(dx) * 1.15 {
                if !isLandscape {
                    dragAction = .dismiss
                } else {
                    let fraction = min(max(startLocation.x / max(size.width, 1), 0), 1)
                    if fraction < 0.333 {
                        dragAction = .brightness
                        dragStartBrightness = UIScreen.main.brightness
                    } else if fraction < 0.666 {
                        dragAction = .dismiss
                    } else {
                        dragAction = .volume
                        dragStartVolume = player.volume
                    }
                }
                lastHapticTick = -1
            } else {
                return
            }
        }

        switch dragAction {
        case .seek:
            let total = resolvedDuration()
            guard total.isFinite, total > 0 else { return }
            let configured = UserDefaults.standard.integer(forKey: "PeachSeekSecondsPerScreen")
            let secondsPerScreen = (configured == 60 || configured == 90 || configured == 120) ? Double(configured) : 90
            let target = min(max(0, dragStartTime + Double(dx / max(size.width, 1)) * secondsPerScreen), total)
            dragPreviewTime = target
            let tick = Int(target / 3)
            if tick != lastHapticTick {
                lastHapticTick = tick
                UISelectionFeedbackGenerator().selectionChanged()
            }
            hud = PlayerHUD(symbol: "gobackward", text: "\(clock(target)) / \(clock(total))")
        case .brightness:
            let target = min(max(0, dragStartBrightness - dy / max(size.height, 1)), 1)
            UIScreen.main.brightness = target
            let tick = Int(target * 20)
            if tick != lastHapticTick {
                lastHapticTick = tick
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            hud = PlayerHUD(symbol: "sun.max.fill", text: "亮度 \(Int(target * 100))%")
        case .volume:
            let target = min(max(0, dragStartVolume - Float(dy / max(size.height, 1))), 1)
            player.volume = target
            let tick = Int(target * 20)
            if tick != lastHapticTick {
                lastHapticTick = tick
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            hud = PlayerHUD(symbol: target <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill", text: "音量 \(Int(target * 100))%")
        case .dismiss:
            let threshold: CGFloat = 120
            let height = max(translation.height, 0)
            let progress = min(max(height / threshold, 0), 1)
            if progress >= 1 {
                hud = PlayerHUD(symbol: "chevron.down.circle.fill", text: "松手退出播放")
                if lastHapticTick != 100 {
                    lastHapticTick = 100
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                }
            } else {
                let percent = Int((progress * 100).rounded())
                hud = PlayerHUD(symbol: "chevron.down", text: "下拉退出 \(percent)%")
            }
        case .none:
            break
        }
    }

    private func handlePanEnded(translation: CGSize, size: CGSize) {
        let action = dragAction
        let target = dragPreviewTime
        dragAction = .none
        dragPreviewTime = nil
        settleHUD()
        lastHapticTick = -1
        switch action {
        case .seek:
            if let target { seek(to: target) }
        case .dismiss:
            if translation.height > 120,
               abs(translation.height) > abs(translation.width) * 1.2 {
                close(viaPullDown: true)
            }
        case .brightness, .volume, .none:
            break
        }
    }

    // MARK: - 字幕

    private func prepareSubtitles(for source: MOMPlayerSource) {
        let key = source.subtitleCode.isEmpty ? (plan?.title ?? title) : source.subtitleCode
        let tracks = MOMCaptionStore.shared.tracks(videoKey: key, localVideoPath: source.localVideoPath)
        captionTracks = tracks
        let selected = MOMCaptionStore.shared.selectedTrack(
            videoKey: key,
            localVideoPath: source.localVideoPath
        )
        selectedCaption = selected
        captionOffset = selected.map { MOMCaptionStore.shared.offsetSeconds(for: $0) } ?? 0
        loadRenderer(for: selected)
    }

    private func selectCaption(_ track: MOMCaptionTrack?) {
        selectedCaption = track
        MOMCaptionStore.shared.select(track, videoKey: subtitleKey)
        captionOffset = track.map { MOMCaptionStore.shared.offsetSeconds(for: $0) } ?? 0
        loadRenderer(for: track)
    }

    private func loadRenderer(for track: MOMCaptionTrack?) {
        guard let track else {
            renderer = nil
            captionText = nil
            return
        }
        let path = track.path
        Task.detached(priority: .userInitiated) {
            let parsed = MOMCaptionRenderer(path: path)
            await MainActor.run {
                guard selectedCaption?.path == path else { return }
                renderer = parsed
                updateCaption(at: currentTime)
            }
        }
    }

    private func updateCaption(at time: Double) {
        guard let renderer else {
            captionText = nil
            return
        }
        let adjusted = max(0, time + captionOffset)
        let next = renderer.text(at: adjusted)
        if next != captionText {
            captionText = next
        }
    }

    private var subtitleContentTypes: [UTType] {
        let types = ["srt", "vtt", "ass", "ssa"].compactMap { UTType(filenameExtension: $0) }
        return types.isEmpty ? [.plainText] : types
    }

    private func importSubtitle(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                let track = try MOMCaptionStore.shared.importSubtitle(from: url, videoKey: subtitleKey)
                captionTracks = MOMCaptionStore.shared.tracks(
                    videoKey: subtitleKey,
                    localVideoPath: plan?.primaryLocalVideoPath
                )
                selectCaption(track)
                flashHUD(PlayerHUD(symbol: "captions.bubble.fill", text: "已导入字幕"))
            } catch {
                flashHUD(PlayerHUD(symbol: "exclamationmark.triangle", text: "字幕导入失败"))
            }
        case .failure:
            flashHUD(PlayerHUD(symbol: "exclamationmark.triangle", text: "字幕导入失败"))
        }
    }

    private func adjustCaptionOffset(by delta: Double) {
        guard let selectedCaption else { return }
        captionOffset = max(-60, min(60, captionOffset + delta))
        MOMCaptionStore.shared.setOffset(captionOffset, for: selectedCaption)
        updateCaption(at: currentTime)
        flashHUD(PlayerHUD(symbol: "timer", text: String(format: "字幕偏移 %+.1f 秒", captionOffset)))
    }

    private func resetCaptionOffset() {
        guard let selectedCaption else { return }
        captionOffset = 0
        MOMCaptionStore.shared.setOffset(0, for: selectedCaption)
        updateCaption(at: currentTime)
    }

    // MARK: - 状态与工具

    private func startStatsTimer() {
        statsTask?.cancel()
        statsTask = Task { @MainActor in
            while !Task.isCancelled {
                stats.update(player: player, title: plan?.title ?? title)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func errorStatus(for item: AVPlayerItem) -> Int {
        guard let event = item.errorLog()?.events.last else { return 0 }
        return Int(event.errorStatusCode)
    }

    private func recordBuffering() {
        guard status == .ready else { return }
        let now = Date()
        bufferingTimes = bufferingTimes.filter { now.timeIntervalSince($0) < 180 }
        bufferingTimes.append(now)
        // 单次等待已经有 25 秒 stall watchdog；这里只拦真正反复起停的线路。
        // 旧版 30 秒内 3 次就判失败，慢网正常抖动会被误杀；现在放宽到 180 秒内 12 次，
        // 触发后先走 handleFailure 的换源/换线恢复，只有所有候选都失败才落到失败页。
        guard bufferingTimes.count >= 12 else { return }
        bufferingTimes.removeAll()
        handleFailure(
            NSError(domain: "MOM.Player", code: 503, userInfo: [NSLocalizedDescriptionKey: "多次缓冲，正在切换线路"]),
            status: 0
        )
    }

    private func startStallWatchdog() {
        guard stallTask == nil else { return }
        stallTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard !Task.isCancelled, status == .ready else { return }
            guard player.timeControlStatus == .waitingToPlayAtSpecifiedRate else {
                stallTask = nil
                return
            }
            stallTask = nil
            handleFailure(
                NSError(domain: "MOM.Player", code: 408, userInfo: [NSLocalizedDescriptionKey: "播放缓冲超时"]),
                status: 0
            )
        }
    }

    private func startStartupWatchdog() {
        startupTask?.cancel()
        startupTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, status != .ready || !didMeasureStartup else { return }
            if status == .ready, player.timeControlStatus == .playing { return }
            handleFailure(
                NSError(domain: "MOM.Player", code: 408, userInfo: [NSLocalizedDescriptionKey: "起播超时"]),
                status: 0
            )
        }
    }

    private func measureStartupIfNeeded() {
        guard !didMeasureStartup else { return }
        didMeasureStartup = true
        startupDuration = max(0, Date().timeIntervalSince(startedAt))
        let sourceLabel = plan?.sources[safe: sourceIndex]?.label ?? "-"
        MOMPlayerLog.write(String(format: "起播耗时 %.2fs source=%@", startupDuration ?? 0, sourceLabel))
        guard UserDefaults.standard.bool(forKey: "mom.one.showStartupDuration") else { return }
        showStartupBadge = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            showStartupBadge = false
        }
    }

    /// 播放期间底栏必须自动收起：旧版本把落盘的 0 当成「永不隐藏」，
    /// 且 KVO 缓冲态与 ready 的先后顺序会让定时器一次都不排期。
    private var effectiveIdleHideSeconds: Int {
        let defaults = UserDefaults.standard
        let key = "PeachFullscreenIdleHideSeconds"
        guard defaults.object(forKey: key) != nil else { return 3 }
        let configured = defaults.integer(forKey: key)
        return (configured == 5 || configured == 10) ? configured : 3
    }

    private func isPlaybackActive() -> Bool {
        isPlaying || player.timeControlStatus == .playing || player.rate > 0
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard status == .ready, isPlaybackActive() else { return }
        let delay = effectiveIdleHideSeconds
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
            guard !Task.isCancelled,
                  dragAction == .none,
                  !isScrubbing,
                  !isPinching,
                  !isHoldingSpeed,
                  status == .ready,
                  isPlaybackActive() else { return }
            withAnimation(Motion.control) {
                controlsVisible = false
            }
        }
    }

    /// 手势松手后让 HUD 再停留 650ms，快速滑动也能看清图标与数值。
    private func settleHUD() {
        guard let current = hud else { return }
        hudTask?.cancel()
        hudTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled, hud == current else { return }
            hud = nil
        }
    }

    private func flashHUD(_ value: PlayerHUD) {
        hudTask?.cancel()
        hud = value
        hudTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            if hud == value { hud = nil }
        }
    }

    private func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    // MARK: - 横屏

    private var currentOrientation: UIInterfaceOrientation? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.interfaceOrientation
    }

    private func followVideoOrientation(_ item: AVPlayerItem) {
        let size = item.presentationSize
        if size.width > 0, size.height > 0 {
            applyVideoOrientationIfNeeded(for: item, size: size)
        } else {
            probeVideoTrackOrientation(for: item)
        }
    }

    /// presentationSize 在 ready 时可能仍为零；兜底读取视频轨 naturalSize，
    /// 同时处理旋转矩阵，确保 HLS / 自定义 AVAsset 也能按源横竖比例自动切屏。
    private func probeVideoTrackOrientation(for item: AVPlayerItem) {
        let itemID = ObjectIdentifier(item)
        guard videoOrientationItemID != itemID, !orientationManuallyChosen else { return }
        videoOrientationTask?.cancel()
        videoOrientationTask = Task { @MainActor in
            do {
                let tracks = try await item.asset.loadTracks(withMediaType: .video)
                guard !Task.isCancelled, player.currentItem === item, let track = tracks.first else { return }
                let natural = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                guard !Task.isCancelled, player.currentItem === item else { return }
                let rect = CGRect(origin: .zero, size: natural).applying(transform)
                applyVideoOrientationIfNeeded(
                    for: item,
                    size: CGSize(width: abs(rect.width), height: abs(rect.height))
                )
            } catch {
                // 轨道信息不可用时继续等待 presentationSize KVO。
            }
        }
    }

    private func applyVideoOrientationIfNeeded(for item: AVPlayerItem, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let itemID = ObjectIdentifier(item)
        guard videoOrientationItemID != itemID, !orientationManuallyChosen else { return }
        let longSide = max(size.width, size.height)
        let shortSide = min(size.width, size.height)
        guard longSide - shortSide > longSide * 0.02 else { return }
        videoOrientationItemID = itemID
        videoOrientationTask?.cancel()
        videoOrientationTask = nil
        let videoIsLandscape = size.width > size.height
        let current = currentOrientation
        let currentlyLandscape = current?.isLandscape ?? (isLandscape || geometryLandscape)
        if videoIsLandscape != currentlyLandscape {
            if !orientationRequested {
                originalOrientation = current
            }
            orientationRequested = true
            requestOrientation(videoIsLandscape ? .landscapeRight : .portrait)
        } else if originalOrientation == nil {
            originalOrientation = current
        }
        MOMPlayerLog.write("视频方向 \(Int(size.width))x\(Int(size.height)) → \(videoIsLandscape ? "横屏" : "竖屏")")
    }

    /// 横竖屏切换时给画面一个系统 zoom 风格的缩放脉冲：旋转完成瞬间从 0.94 回弹到 1。
    /// SwiftUI 当前没有横竖屏旋转的原生 zoom API，这里复用导航 zoom 的观感曲线补齐画面转场。
    private func playOrientationZoomPulse() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            orientationZoomPulse = 0.94
        }
        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
            orientationZoomPulse = 1
        }
    }

    private func toggleFullscreen() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        orientationManuallyChosen = true
        if originalOrientation == nil {
            originalOrientation = currentOrientation
        }
        orientationRequested = true
        if isLandscape {
            requestOrientation(.portrait)
            isLandscape = false
        } else {
            requestOrientation(.landscapeRight)
            isLandscape = true
        }
    }

    private func requestOrientation(_ orientation: UIInterfaceOrientation) {
        let mask: UIInterfaceOrientationMask
        switch orientation {
        case .landscapeLeft:
            mask = .landscapeLeft
        case .landscapeRight:
            mask = .landscapeRight
        case .portraitUpsideDown:
            mask = .portraitUpsideDown
        default:
            mask = .portrait
        }
        if #available(iOS 16.0, *) {
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first else { return }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
            scene.windows.first(where: { $0.isKeyWindow })?
                .rootViewController?
                .setNeedsUpdateOfSupportedInterfaceOrientations()
        } else {
            UIDevice.current.setValue(orientation.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    private func restoreOrientationIfNeeded() {
        guard orientationRequested else { return }
        orientationRequested = false
        let target = originalOrientation ?? .portrait
        originalOrientation = nil
        switch target {
        case .landscapeLeft:
            requestOrientation(.landscapeLeft)
        case .landscapeRight:
            requestOrientation(.landscapeRight)
        case .portraitUpsideDown:
            requestOrientation(.portraitUpsideDown)
        default:
            requestOrientation(.portrait)
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
    }
}

/// 兼容既有业务模块的调用名；实现只有一个 `WMPlayerView`。
public typealias MOMPlayerView = WMPlayerView

// MARK: - 播放信息与在线字幕 Sheet（Sheet 不使用动态背景）

struct MOMPlaybackInfoView: View {
    @ObservedObject var model: MOMPlaybackStatsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MOMNavigationStack {
            List {
                ForEach(model.rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(row.title)
                            .momScaledFont(13, weight: .medium)
                            .foregroundStyle(TextColor.secondary)
                        Spacer(minLength: 8)
                        Text(row.value)
                            .momScaledFont(13, weight: .semibold)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(2)
                    }
                    .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
                }
            }
            .modifier(MOMListBackground())
            .navigationTitle("视频信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(Brand.accentText)
                }
            }
        }
        .navigationViewStyle(.stack)
        .modifier(MOMSheetDetents())
    }
}

// MARK: - Sheet 兼容

private struct MOMSheetDetents: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}

private struct MOMListBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .scrollContentBackground(.hidden)
                .background(Color.clear)
        } else {
            content
                .background(Color.clear)
        }
    }
}

// MARK: - 玻璃

/// 非按钮的自定义浮层（HUD / 失败面板）继续使用系统 `glassEffect`：
/// `glassEffect` 的设计用途是给自定义视图提供原生玻璃背景，而不是替代按钮原生样式。
/// 按钮的统一入口在 `playerCircleButton`、`zoomResetButton`、`videoSizeMenu`、
/// `airPlayButton`，全部尺寸 44pt，统一走 UIKit 原生玻璃底座
/// （MOMDesign.MOMNativeGlassButton / MOMNativeGlassMenuButton / MOMNativeGlassBackdrop）。
private struct MOMGlassCapsule: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Capsule().fill(scheme == .dark ? Color.black.opacity(0.72) : Color.white.opacity(0.88)))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content.background(.ultraThinMaterial, in: Capsule())
        }
    }
}

private struct MOMGlassPanel: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
        if reduceTransparency {
            content.background(shape.fill(scheme == .dark ? Color.black.opacity(0.84) : Color.white.opacity(0.92)))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
