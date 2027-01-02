import SwiftUI
import MOMDesign
import MOMHub
import MOMBox

/// 底栏「订阅」：唯一订阅入口。
/// Hub（JSON）与 BOX（WeBox）各自独立存储、独立导入、独立播放，禁止混用；
/// 两侧仅用「Hub 订阅」「BOX 订阅」标题分隔，标题只在对应源已导入后显示，无源时不保留空白占位。
struct SubscriptionSection: View {
    @Namespace private var zoomNamespace

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack { page }
        } else {
            NavigationView { page }
                .navigationViewStyle(.stack)
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.md) {
                HubSection(embeddedInParentScroll: true, parentZoomNamespace: zoomNamespace)
                BOXSection(embeddedInParentScroll: true, parentZoomNamespace: zoomNamespace)
            }
            .padding(.top, Space.sm)
            .padding(.bottom, Space.xxxl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .momPadReadableWidth(1040)
        }
        .momScrollDismissKeyboard()
        .background {
            DynamicBackground().ignoresSafeArea()
        }
        .navigationTitle("订阅")
        .navigationBarTitleDisplayMode(.large)
        .showsTabBar()
        .onAppear {
            HubExternalImportRegistry.shared.importer = BOXSubscriptionBridge.shared
        }
        .task {
            HubExternalImportRegistry.shared.importer = BOXSubscriptionBridge.shared
        }
    }
}