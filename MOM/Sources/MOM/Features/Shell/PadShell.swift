import SwiftUI
import MOMDesign
import MOMFlash

// MARK: - iPad 大屏壳层
/// 仅在 iPad 上由 RootShell 选择，iPhone 继续走原 TabView 路径。
/// iPadOS 18+ 用系统 `.sidebarAdaptable`，由系统处理侧边栏折叠、窗口缩放与紧凑回退；
/// iPadOS 15–17 用同一组页面内容加自定义侧边栏，保留同一套导航语义。
struct PadShell: View {
    @Binding var selection: BottomTab

    var body: some View {
        Group {
            if #available(iOS 18.0, *) {
                PadSidebarAdaptableShell(selection: $selection)
            } else {
                PadLegacySidebarShell(selection: $selection)
            }
        }
        .environment(\.momPadWideLayout, true)
    }
}

// MARK: - iPadOS 18+：系统可适应侧边栏
@available(iOS 18.0, *)
private struct PadSidebarAdaptableShell: View {
    @Binding var selection: BottomTab

    var body: some View {
        let _ = StartupTrace.mark("PadSidebarAdaptableShell.body 求值")
        TabView(selection: $selection) {
            Tab(BottomTab.library.title, systemImage: symbol(for: .library), value: BottomTab.library) {
                LibrarySection()
            }

            Tab(BottomTab.flash.title, systemImage: symbol(for: .flash), value: BottomTab.flash) {
                FlashSection()
                    .modifier(FlashChrome())
            }

            Tab(BottomTab.one.title, systemImage: symbol(for: .one), value: BottomTab.one) {
                DiscoverSection()
            }

            Tab(BottomTab.subscriptions.title, systemImage: symbol(for: .subscriptions), value: BottomTab.subscriptions) {
                SubscriptionSection()
            }

            Tab(BottomTab.settings.title, systemImage: symbol(for: .settings), value: BottomTab.settings) {
                TabPage(title: BottomTab.settings.title) { SettingsSection() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }

    private func symbol(for tab: BottomTab) -> String {
        selection == tab ? tab.selectedIcon : tab.icon
    }
}

// MARK: - iPadOS 15–17：同一页面内容 + 固定原生侧边栏
private struct PadLegacySidebarShell: View {
    @Binding var selection: BottomTab

    var body: some View {
        let _ = StartupTrace.mark("PadLegacySidebarShell.body 求值")
        GeometryReader { geometry in
            let sidebarWidth = min(max(geometry.size.width * 0.24, 232), 300)
            HStack(spacing: 0) {
                PadLegacySidebar(selection: $selection)
                    .frame(width: sidebarWidth)

                activeContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
            .background(DynamicBackground().ignoresSafeArea())
        }
    }

    @ViewBuilder
    private var activeContent: some View {
        switch selection {
        case .library:
            LibrarySection()
        case .flash:
            FlashSection()
                .modifier(FlashChrome())
        case .one:
            DiscoverSection()
        case .subscriptions:
            SubscriptionSection()
        case .settings:
            TabPage(title: BottomTab.settings.title) { SettingsSection() }
        }
    }
}

private struct PadLegacySidebar: View {
    @Binding var selection: BottomTab

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, Space.md)
                .padding(.top, Space.md)
                .padding(.bottom, Space.lg)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("导航")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, Space.sm)
                        .padding(.bottom, Space.xxs)

                    ForEach(BottomTab.allCases) { tab in
                        sidebarRow(tab)
                    }
                }
                .padding(.horizontal, Space.sm)
                .padding(.bottom, Space.xxxl)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
        }
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 0.5)
                .ignoresSafeArea()
        }
    }

    private var header: some View {
        HStack(spacing: Space.sm) {
            Image(systemName: "play.rectangle.fill")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text("MOM")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
                Text("媒体库")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("MOM 媒体库")
    }

    private func sidebarRow(_ tab: BottomTab) -> some View {
        let selected = selection == tab
        return Button {
            selection = tab
        } label: {
            HStack(spacing: Space.sm) {
                Image(systemName: selected ? tab.selectedIcon : tab.icon)
                    .font(.body.weight(.semibold))
                    .frame(width: 24)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)

                Text(tab.title)
                    .font(.body.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.sm)
            .frame(minHeight: 46)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .overlay {
                            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                .stroke(Color.accentColor.opacity(0.22), lineWidth: 0.5)
                        }
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(.momRowPress)
        .accessibilityLabel(tab.title)
        .accessibilityValue(selected ? "已选择" : "")
    }
}