import SwiftUI
import UIKit
import MOMDesign

// MARK: - 手势层
/// 用 UIKit 手势识别器替代 SwiftUI 的 DragGesture：
/// 只有横向速度明显大于纵向时才接管，纵向交给 ScrollView，翻页不会被抢走。
/// 单击/双击也在这里判定，避免和翻页手势互相等待。
struct FlashGestureLayer: UIViewRepresentable {
    var onSingleTap: () -> Void
    var onDoubleTap: () -> Void
    var onScrubBegan: () -> Void
    var onScrubChanged: (CGFloat) -> Void   // 位移占宽度的比例
    var onScrubEnded: () -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true

        let coordinator = context.coordinator

        let single = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleSingleTap))
        let double = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleDoubleTap))
        double.numberOfTapsRequired = 2
        single.require(toFail: double)

        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator

        view.addGestureRecognizer(single)
        view.addGestureRecognizer(double)
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.host = uiView
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: FlashGestureLayer
        weak var host: UIView?

        init(_ parent: FlashGestureLayer) {
            self.parent = parent
        }

        /// 只接管横向滑动，纵向留给外层 ScrollView 翻页
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.5
        }

        /// 与外层滚动同时识别，避免互相阻塞
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc func handleSingleTap() {
            parent.onSingleTap()
        }

        @objc func handleDoubleTap() {
            parent.onDoubleTap()
        }

        @objc func handlePan(_ pan: UIPanGestureRecognizer) {
            let width = max(pan.view?.bounds.width ?? 1, 1)
            switch pan.state {
            case .began:
                parent.onScrubBegan()
            case .changed:
                parent.onScrubChanged(pan.translation(in: pan.view).x / width)
            case .ended, .cancelled, .failed:
                parent.onScrubEnded()
            default:
                break
            }
        }
    }
}

// MARK: - 原生按钮表面
/// 尺寸完全由 label 决定（44x44），不额外撑开：
/// iOS 26 用系统可交互液态玻璃 glassEffect(.regular.interactive())，按下反馈由系统给；
/// 低版本退回系统材质 + 描边，不叠加任何自绘高亮层。
struct FlashButtonSurface: ViewModifier {
    enum Kind {
        case circle
        case capsule
    }

    let kind: Kind

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            switch kind {
            case .circle:
                content.glassEffect(.regular.interactive(), in: Circle())
            case .capsule:
                content.glassEffect(.regular.interactive(), in: Capsule())
            }
        } else {
            switch kind {
            case .circle:
                content
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
            case .capsule:
                content
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
            }
        }
    }
}
