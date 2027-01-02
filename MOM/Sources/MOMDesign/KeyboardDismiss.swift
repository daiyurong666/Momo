import SwiftUI
import UIKit

/// 点击键盘以外的任意位置收起输入法：手势挂在主窗口上，不拦截按钮与滚动，只在输入框外生效。
/// 用于买瓜、JAV、Jable、全局搜索等所有搜索输入场景。
public extension View {
    func momDismissKeyboardOnTap() -> some View {
        background(
            MOMKeyboardDismissAnchor()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        )
    }

    @ViewBuilder
    func momScrollDismissKeyboard() -> some View {
        if #available(iOS 16.0, *) {
            scrollDismissesKeyboard(.immediately)
        } else {
            self
        }
    }
}

private struct MOMKeyboardDismissAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> MOMKeyboardDismissView {
        let view = MOMKeyboardDismissView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: MOMKeyboardDismissView, context: Context) {}
}

final class MOMKeyboardDismissView: UIView, UIGestureRecognizerDelegate {
    private weak var attachedWindow: UIWindow?
    private var tapRecognizer: UITapGestureRecognizer?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attach(to: window)
    }

    deinit {
        if let recognizer = tapRecognizer {
            attachedWindow?.removeGestureRecognizer(recognizer)
        }
    }

    private func attach(to newWindow: UIWindow?) {
        if attachedWindow === newWindow, tapRecognizer != nil { return }
        if let old = tapRecognizer {
            attachedWindow?.removeGestureRecognizer(old)
            tapRecognizer = nil
        }
        attachedWindow = newWindow
        guard let newWindow else { return }
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = self
        newWindow.addGestureRecognizer(recognizer)
        tapRecognizer = recognizer
    }

    @objc private func handleTap() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var current: UIView? = touch.view
        while let view = current {
            if view is UITextField
                || view is UITextView
                || view is UISearchBar
                || view.conforms(to: UITextInput.self) {
                return false
            }
            current = view.superview
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}