import SwiftUI
import AVFoundation
import MOMDesign
import AVKit
import UIKit

// MARK: - 画面层

/// 5.1 `WMPlayer` 的 `AVPlayerLayer` 画面层移植。
/// 只负责渲染与缩放，所有手势统一走 SwiftUI 覆盖层，避免和 UIKit 手势互相抢 touch。
struct WMPlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    var gravity: AVLayerVideoGravity = .resizeAspect
    var zoomScale: CGFloat = 1
    var onLayerReady: ((AVPlayerLayer) -> Void)? = nil

    func makeUIView(context: Context) -> WMPlayerLayerContainer {
        let view = WMPlayerLayerContainer()
        view.backgroundColor = .black
        view.clipsToBounds = true
        view.playerLayer.player = player
        view.playerLayer.videoGravity = gravity
        view.playerLayer.setAffineTransform(.identity)
        onLayerReady?(view.playerLayer)
        return view
    }

    func updateUIView(_ uiView: WMPlayerLayerContainer, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        if uiView.playerLayer.videoGravity != gravity {
            uiView.playerLayer.videoGravity = gravity
        }
        let scale = max(0.5, min(3, zoomScale))
        uiView.playerLayer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        onLayerReady?(uiView.playerLayer)
    }
}

final class WMPlayerLayerContainer: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

// MARK: - 画中画

/// 5.1 `WMPlayer` 使用 AVPlayerLayer 自带画中画；这里保留同一能力。
/// 画中画按钮和 AirPlay 按钮独立于系统播放器控制栏，不再回退到系统播放器。
@MainActor
final class WMPlayerPictureInPicture: NSObject, ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var isSupported = AVPictureInPictureController.isPictureInPictureSupported()

    private var controller: AVPictureInPictureController?
    private weak var layer: AVPlayerLayer?
    private var autoStartEnabled = false

    func setAutoStart(_ enabled: Bool) {
        autoStartEnabled = enabled
        controller?.canStartPictureInPictureAutomaticallyFromInline = enabled
    }

    func attach(layer: AVPlayerLayer) {
        guard self.layer !== layer else { return }
        self.layer = layer
        controller?.delegate = nil
        guard isSupported else {
            controller = nil
            return
        }
        let next = AVPictureInPictureController(playerLayer: layer)
        next?.delegate = self
        next?.canStartPictureInPictureAutomaticallyFromInline = autoStartEnabled
        controller = next
    }

    @discardableResult
    func toggle() -> Bool {
        guard let controller else { return false }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        } else {
            return false
        }
        return true
    }

    func stop() {
        if controller?.isPictureInPictureActive == true {
            controller?.stopPictureInPicture()
        }
    }
}

extension WMPlayerPictureInPicture: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in self.isActive = true }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in self.isActive = false }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor in self.isActive = false }
    }
}

// MARK: - AirPlay

/// `AVRoutePickerView` 的系统原生 AirPlay 面板；只在 WM 顶栏占一个按钮位。
struct WMAirPlayButton: UIViewRepresentable {
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        view.tintColor = .label
        view.activeTintColor = .label
        view.prioritizesVideoDevices = true
        view.backgroundColor = .clear
        view.accessibilityLabel = "AirPlay"
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        uiView.tintColor = .label
        uiView.activeTintColor = .label
    }
}

// MARK: - 进度条

/// 5.1 WMPlayer 的底部进度条移植：已播 / 已缓冲 / 剩余三段轨道，
/// 拖动时在拇指上方显示时间气泡，松手才 seek，避免拖动过程反复请求。
struct WMPlayerScrubber: View {
    let value: Double
    let duration: Double
    let buffered: Double
    var isPreviewing: Bool = false
    let onEditingChanged: (Bool) -> Void
    let onChanged: (Double) -> Void
    let onEnded: (Double) -> Void

    @State private var dragValue: Double?
    @State private var isDragging = false

    private var displayValue: Double {
        min(max(dragValue ?? value, 0), max(duration, 0.001))
    }

    private var progress: CGFloat {
        guard duration > 0.001 else { return 0 }
        return CGFloat(displayValue / duration)
    }

    private var bufferedProgress: CGFloat {
        guard duration > 0.001 else { return 0 }
        return CGFloat(min(max(buffered / duration, 0), 1))
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let thumbSize: CGFloat = isDragging ? 18 : 14
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.24))
                    .frame(height: 4)

                Capsule()
                    .fill(Color.white.opacity(0.34))
                    .frame(width: width * bufferedProgress, height: 4)

                Capsule()
                    .fill(Brand.accent)
                    .frame(width: max(0, min(width, width * progress)), height: 4)

                Circle()
                    .fill(Brand.accent)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.28), radius: 3, x: 0, y: 1)
                    .offset(x: max(0, min(width - thumbSize, width * progress - thumbSize / 2)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard duration > 0.001 else { return }
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                        let ratio = min(max(gesture.location.x / width, 0), 1)
                        let next = ratio * duration
                        dragValue = next
                        onChanged(next)
                    }
                    .onEnded { gesture in
                        guard duration > 0.001 else { return }
                        let ratio = min(max(gesture.location.x / width, 0), 1)
                        let next = ratio * duration
                        dragValue = next
                        onEnded(next)
                        isDragging = false
                        dragValue = nil
                    }
            )
            .overlay(alignment: .topLeading) {
                if isDragging {
                    Text(Self.clock(displayValue))
                        .momScaledFont(12, weight: .semibold)
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.78), in: Capsule())
                        .offset(x: max(0, min(width - 64, width * progress - 32)), y: -30)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height: 36)
        .contentShape(Rectangle())
        .accessibilityElement()
        .accessibilityLabel("播放进度")
        .accessibilityValue(Self.clock(value))
    }

    static func clock(_ seconds: Double) -> String {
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
}

// MARK: - 按钮反馈

/// 5.1 WMPlayer 控制按钮的按压反馈：轻微缩放 + 透明度，不改变玻璃材质。
struct WMPlayerPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.9 : 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72), value: configuration.isPressed)
    }
}