import SwiftUI

// MARK: - 上下栏外观：全局恢复 iOS 原生设计
/// 不再通过 UIAppearance 写入任何自定义导航栏 / 标签栏外观，
/// 也不再用 SwiftUI 的工具栏背景隐藏或滚动边缘隐藏开关去压制系统栏。
///
/// - iOS 26+：顶部导航栏由系统绘制原生 Liquid Glass（透明底 + 玻璃卡片式栏按钮/返回胶囊 +
///   系统滚动边缘效果），底部标签栏同样是系统原生 Liquid Glass 悬浮胶囊。
/// - iOS 15–25：顶部导航栏与底部标签栏均使用系统默认外观（原生材质、原生滚动边缘过渡）。
///
/// 保留 `BarAppearance.configure()` 作为启动入口，内部为空实现，调用方无需改动。
public enum BarAppearance {
    public static func configure() {
        // 全局恢复 iOS 原生设计：不覆盖任何系统栏外观。
    }
}