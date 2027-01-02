import UIKit
import MOMDesign

// MARK: - 屏幕方向切换
/// Info.plist 已放开 iPhone 四个方向，这里只负责把当前 scene 转到目标方向。
/// iOS 16+ 走官方 requestGeometryUpdate；iOS 15 走 KVC 兜底。
enum OrientationSwitcher {
    static func toLandscape() {
        request(.landscapeRight)
    }

    static func toPortrait() {
        request(.portrait)
    }

    private static func request(_ mask: UIInterfaceOrientationMask) {
        if #available(iOS 16.0, *) {
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
                ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
            else { return }

            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
            scene.windows
                .compactMap { $0.rootViewController }
                .forEach { $0.setNeedsUpdateOfSupportedInterfaceOrientations() }
        } else {
            let target: UIInterfaceOrientation = (mask == .portrait) ? .portrait : .landscapeRight
            UIDevice.current.setValue(target.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }
}