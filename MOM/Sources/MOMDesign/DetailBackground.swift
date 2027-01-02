import SwiftUI
import UIKit

/// 详情页专用底色。
/// 全应用统一使用动态背景：根页、二级页与详情页切换时保持同一张画布，
/// 详情页在 zoom 转场中缩放时也不会露出系统不透明黑底。
public struct DetailBackground: View {
    public init() {}

    public var body: some View {
        DynamicBackground()
            .ignoresSafeArea()
    }
}

/// Sheet 原生表面：默认透明，让系统 Sheet 自己绘制的 iOS 原生液态玻璃材质透出来。
/// 仅当系统开启「降低透明度」时退回系统语义实色，保证可读性。
public struct SheetSurfaceBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init() {}

    public var body: some View {
        if reduceTransparency {
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea()
        } else {
            Color.clear
        }
    }
}