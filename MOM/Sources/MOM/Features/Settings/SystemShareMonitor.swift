import Foundation
import UIKit
import ObjectiveC
import MOMDesign

/// 系统分享面板监测：记录任何 UIActivityViewController 的呈现路径与调用栈，
/// 用于定位非用户主动点击触发的系统分享弹窗（例如隐藏 WebView 的 Web Share API）。
enum SystemShareMonitor {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        swizzle(
            UIViewController.self,
            original: #selector(UIViewController.present(_:animated:completion:)),
            replacement: #selector(UIViewController.mom_monitor_present(_:animated:completion:))
        )
        swizzle(
            UIViewController.self,
            original: #selector(UIViewController.viewDidAppear(_:)),
            replacement: #selector(UIViewController.mom_monitor_viewDidAppear(_:))
        )
    }

    private static func swizzle(_ cls: AnyClass, original: Selector, replacement: Selector) {
        guard let originalMethod = class_getInstanceMethod(cls, original),
              let replacementMethod = class_getInstanceMethod(cls, replacement) else { return }
        method_exchangeImplementations(originalMethod, replacementMethod)
    }

    static func stackSummary() -> String {
        let frames = Thread.callStackSymbols.prefix(16)
            .map { $0.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }
            .joined(separator: " | ")
        return String(frames.prefix(1400))
    }
}

extension UIViewController {
    @objc func mom_monitor_present(
        _ viewControllerToPresent: UIViewController,
        animated flag: Bool,
        completion: (() -> Void)? = nil
    ) {
        if viewControllerToPresent is UIActivityViewController {
            MOMRuntimeLog.log("[系统分享监测] present UIActivityViewController from=\(type(of: self)) stack=\(SystemShareMonitor.stackSummary())")
        }
        mom_monitor_present(viewControllerToPresent, animated: flag, completion: completion)
    }

    @objc func mom_monitor_viewDidAppear(_ animated: Bool) {
        if self is UIActivityViewController {
            MOMRuntimeLog.log("[系统分享监测] UIActivityViewController 已显示 stack=\(SystemShareMonitor.stackSummary())")
        }
        mom_monitor_viewDidAppear(animated)
    }
}