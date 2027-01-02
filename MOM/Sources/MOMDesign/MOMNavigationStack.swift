import SwiftUI

/// 全局统一的导航容器：iOS 16+ 使用系统 `NavigationStack`，保留原生 push / pop 与左缘返回；
/// iOS 15 回退为堆栈式 `NavigationView`。
public struct MOMNavigationStack<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack {
                content
            }
        } else {
            NavigationView {
                content
            }
            .navigationViewStyle(.stack)
        }
    }
}