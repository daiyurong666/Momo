import SwiftUI

// MARK: - iPad 大屏内容宽度
/// 仅由 iPad 大屏壳层显式打开；iPhone 与 iPad 窄分屏默认 false，
/// 保证既有 iPhone 布局路径完全不受影响。
private struct MOMPadWideLayoutKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    var momPadWideLayout: Bool {
        get { self[MOMPadWideLayoutKey.self] }
        set { self[MOMPadWideLayoutKey.self] = newValue }
    }
}

/// 大屏可读宽度：只在 iPad regular 宽度且由 PadShell 打开时生效；
/// 其他环境原样返回，不参与 iPhone 的布局计算。
public struct MOMPadReadableWidth: ViewModifier {
    let maxWidth: CGFloat

    @Environment(\.momPadWideLayout) private var padWideLayout
    @Environment(\.horizontalSizeClass) private var sizeClass

    public init(maxWidth: CGFloat) {
        self.maxWidth = maxWidth
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        if padWideLayout && sizeClass == .regular {
            content
                .frame(maxWidth: maxWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
        } else {
            content
        }
    }
}

public extension View {
    /// iPad 大屏可读宽度；iPhone 与窄分屏直接原样返回。
    func momPadReadableWidth(_ maxWidth: CGFloat = 1040) -> some View {
        modifier(MOMPadReadableWidth(maxWidth: maxWidth))
    }
}