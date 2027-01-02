import SwiftUI
import UIKit
import MOMDesign

/// JAV 模块系统左缘 interactivePop 启用器（与 One / 黄果一致）。
struct JavNativeSwipeBackEnabler: UIViewControllerRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        JavSwipeBackController(coordinator: context.coordinator)
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var navigation: UINavigationController?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let navigation else { return false }
            // 推入/返回转场进行中不再次触发，避免连击导致一次多退一层。
            return navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil
        }
    }

    private final class JavSwipeBackController: UIViewController {
        weak var coordinator: Coordinator?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            let navigation = navigationController
                ?? view.window?.rootViewController.flatMap(Self.findNavigation)
            guard let navigation else { return }
            coordinator?.navigation = navigation
            navigation.interactivePopGestureRecognizer?.delegate = coordinator
            navigation.interactivePopGestureRecognizer?.isEnabled = true
        }

        private static func findNavigation(_ controller: UIViewController) -> UINavigationController? {
            if let navigation = controller as? UINavigationController { return navigation }
            for child in controller.children {
                if let found = findNavigation(child) { return found }
            }
            return controller.presentedViewController.flatMap(findNavigation)
        }
    }
}

/// JAV 模块统一按压反馈（对齐黄果：缩放 0.93 + 透明度 0.76 + 轻触感）。
struct JavPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var scale: CGFloat = 0.93

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? scale : 1))
            .opacity(configuration.isPressed ? 0.76 : 1)
            .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { pressed in
                guard pressed else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
    }
}

/// iOS 26+ 系统液态玻璃圆形按钮底；低版本退回系统 ultraThinMaterial；降低透明度时使用不透明底。
struct JavGlassCircle: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Circle().fill(scheme == .dark ? Color(hex: 0x1E1E24) : .white))
                .overlay(Circle().stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

/// iOS 26+ 系统液态玻璃胶囊底；低版本退回系统 ultraThinMaterial。
struct JavGlassCapsule: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Capsule().fill(scheme == .dark ? Color(hex: 0x1E1E24) : .white))
                .overlay(Capsule().stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

/// JAV 主按钮（播放正片 / 重试 / 跳转）：使用深一档 Brand.accentControl 强调玻璃底，
/// 对应前景统一使用纯白 Brand.onAccentControl，深浅模式与冷启动红/绿强调下均清晰可读；
/// iOS 26+ 用系统液态玻璃承载强调色 tint 与交互反馈，低版本使用实色强调底 + 玻璃高光描边；
/// 降低透明度时保持实色强调底。
struct JavGlassPrimaryButton: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Capsule().fill(Brand.accentControl))
                .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(Brand.accentControl).interactive(), in: Capsule())
        } else {
            content
                .background(Capsule().fill(Brand.accentControl))
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
        }
    }
}

/// 详情页次级玻璃按钮（115 云播独立入口）：保持可读前景色与随机强调色解耦。
struct JavGlassButtonSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        if reduceTransparency {
            content
                .background(shape.fill(scheme == .dark ? Color(hex: 0x1E1E24) : .white))
                .overlay(shape.stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

/// 选中态用冷启动强调色填充；未选中态使用系统玻璃胶囊。
struct JavSelectedCapsule: ViewModifier {
    let selected: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if selected {
            content.background(Brand.accent, in: Capsule())
        } else if reduceTransparency {
            content
                .background(Capsule().fill(scheme == .dark ? Color(hex: 0x1E1E24) : .white))
                .overlay(Capsule().stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}