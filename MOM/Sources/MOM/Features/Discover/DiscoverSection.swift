import SwiftUI
import UIKit
import MOMDesign
import MOMOne
import MOMHuangguo
import MOMJav
import MOMLTX
import MOMLTXSelect
import MOMBuyGua
import MOMSecurity

/// 发现页：仅承载模块入口；订阅已拆分到独立底栏「订阅」标签。
/// 模块入口使用按模块卡片锚定的原生 zoom：源与目的共享唯一 id，返回落回对应模块卡片，
/// 并由 `matchedTransitionSource.clipShape` 按 22pt 圆角逐帧裁剪。
///
/// 页面根结构与设置页 `TabPage` 对齐：
/// `NavigationStack → ScrollView → VStack → 卡片`，根页面使用原生大标题「发现」并声明底栏可见。
struct DiscoverSection: View {
    private struct ModuleEntry: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let opticalScale: CGFloat
        let destination: ModuleDestination
    }

    private enum ModuleDestination {
        case one
        case huangguo
        case jav
        case ltxSelect
        case ltx
        case buyGua
    }

    @Namespace private var zoomNamespace

    private let modules: [ModuleEntry] = [
        ModuleEntry(
            id: "one",
            title: "视频时间线",
            subtitle: "ONE 模块 · 全部分类",
            symbol: "play.rectangle.on.rectangle.fill",
            opticalScale: 1.12,
            destination: .one
        ),
        ModuleEntry(
            id: "huangguo",
            title: "黄果短剧",
            subtitle: "分类 · 排行 · 专题 · 线路",
            symbol: "film.stack.fill",
            opticalScale: 0.82,
            destination: .huangguo
        ),
        ModuleEntry(
            id: "jav",
            title: "JAV",
            subtitle: "JavRanking · JavPlayPro · JavDay · Jable",
            symbol: "sparkles.tv.fill",
            opticalScale: 1.02,
            destination: .jav
        ),
        ModuleEntry(
            id: "ltxSelect",
            title: "LTX精选",
            subtitle: "javcosmos · 日热度 / 周热度 / 销量 · HLS 秒播",
            symbol: "flame.fill",
            opticalScale: 0.95,
            destination: .ltxSelect
        ),
        ModuleEntry(
            id: "ltx",
            title: "LTX专区",
            subtitle: "ltxlib · 磁力 / ed2k · PikPak 秒播",
            symbol: "bolt.horizontal.circle.fill",
            opticalScale: 0.95,
            destination: .ltx
        ),
        ModuleEntry(
            id: "buygua",
            title: "买瓜",
            subtitle: "51吃瓜 · 图文 · 视频",
            symbol: "takeoutbag.and.cup.and.straw.fill",
            opticalScale: 0.65,
            destination: .buyGua
        )
    ]

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack { page }
        } else {
            NavigationView { page }
                .navigationViewStyle(.stack)
        }
    }

    /// 原生大标题「发现」；动态背景作为滚动容器的 background 铺满全屏，
    /// 不再作为 ZStack 兄弟视图，避免撑开根页吞掉导航栏安全区导致标题与卡片错位。
    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.lg) {
                moduleList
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
        .navigationTitle("发现")
        .navigationBarTitleDisplayMode(.large)
        .showsTabBar()
    }

    // MARK: - 模块列表

    private var moduleList: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            ForEach(modules) { entry in
                let zoomID = "discover-module-\(entry.id)"
                NavigationLink {
                    moduleDestination(entry, zoomID: zoomID)
                } label: {
                    moduleCard(entry, zoomID: zoomID)
                }
                .buttonStyle(.momRowPress)
                .padding(.horizontal, Space.margin)
            }
        }
        .padding(.bottom, Space.xxl)
    }

    /// 模块入口按模块卡片锚定的原生 zoom；`navigationTransition(.zoom)` 逐分支直接挂到目的视图上。
    @ViewBuilder
    private func moduleDestination(_ entry: ModuleEntry, zoomID: String) -> some View {
        switch entry.destination {
        case .one:
            OneSection(embeddedInParentNavigation: true, parentZoomNamespace: zoomNamespace)
                .momZoomDestination(id: zoomID, in: zoomNamespace)
        case .huangguo:
            HuangguoSection(embeddedInParentNavigation: true, parentZoomNamespace: zoomNamespace)
                .momZoomDestination(id: zoomID, in: zoomNamespace)
        case .jav:
            JavSection(embeddedInParentNavigation: true, parentZoomNamespace: zoomNamespace)
                .momZoomDestination(id: zoomID, in: zoomNamespace)
        case .ltxSelect:
            LTXSelectSection(embeddedInParentNavigation: true, parentZoomNamespace: zoomNamespace)
                .momZoomDestination(id: zoomID, in: zoomNamespace)
        case .ltx:
            LTXSection(embeddedInParentNavigation: true, parentZoomNamespace: zoomNamespace)
                .momZoomDestination(id: zoomID, in: zoomNamespace)
        case .buyGua:
            BuyGuaSection(parentZoomNamespace: zoomNamespace)
                .momZoomDestination(id: zoomID, in: zoomNamespace)
        }
    }

    /// 卡片前景内容单独作为 zoom 源；液态玻璃通过 `.background` 挂在源视图之外。
    private func moduleCard(_ entry: ModuleEntry, zoomID: String) -> some View {
        HStack(spacing: Space.md) {
            ModuleIconSlot(opticalScale: entry.opticalScale) {
                moduleMark(entry)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(entry.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.body.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .frame(minHeight: 64)
        .padding(Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .momZoomSource(id: zoomID, in: zoomNamespace, cornerRadius: Radius.card)
        .background {
            GlassCard(radius: Radius.card, padding: 0) {
                Color.clear
            }
        }
    }

    @ViewBuilder
    private func moduleMark(_ entry: ModuleEntry) -> some View {
        switch entry.destination {
        case .one:
            oneMark
        case .huangguo:
            huangguoMark
        case .jav:
            JavMarkView()
        case .ltxSelect:
            ltxSelectMark
        case .ltx:
            ltxMark
        case .buyGua:
            BuyGuaMarkView(height: 48)
        }
    }

    private var ltxSelectMark: some View {
        Image(systemName: "flame.fill")
            .symbolRenderingMode(.monochrome)
            .font(.largeTitle)
            .foregroundStyle(.primary)
            .accessibilityLabel("LTX精选")
    }

    private var ltxMark: some View {
        Image(systemName: "bolt.horizontal.circle.fill")
            .symbolRenderingMode(.monochrome)
            .font(.largeTitle)
            .foregroundStyle(.primary)
            .accessibilityLabel("LTX专区")
    }

    @ViewBuilder
    private var huangguoMark: some View {
        if let image = MOMSecureImage.named( "HuangguoMark") {
            Image(uiImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(Color.primary)
                .accessibilityLabel("黄果短剧")
        } else {
            Image(systemName: "film.stack.fill")
                .font(.title2)
                .foregroundStyle(Color.primary)
                .accessibilityLabel("黄果短剧")
        }
    }

    @ViewBuilder
    private var oneMark: some View {
        if let image = MOMSecureImage.named( "OneMark") {
            Image(uiImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(.primary)
                .accessibilityLabel("ONE")
        } else {
            Image(systemName: "play.rectangle.on.rectangle.fill")
                .font(.title2)
                .foregroundStyle(.primary)
                .accessibilityLabel("ONE")
        }
    }
}

/// 四个模块图标共用同一视觉容器：统一 48×48 方形内容框。
/// 四份资源均为 512×512 透明画布，但字形墨迹覆盖率差异大（ONE 11.9% / JAV 16.0% / 黄果 25.3% / 买瓜 40.0%），
/// 这里保持原始比例不变，用 opticalScale 把各图标可见墨迹面积光学拉平，不改变宽高比与素材本身。
private struct ModuleIconSlot<Content: View>: View {
    private let content: Content
    private let opticalScale: CGFloat

    init(opticalScale: CGFloat = 1, @ViewBuilder content: () -> Content) {
        self.opticalScale = opticalScale
        self.content = content()
    }

    var body: some View {
        content
            .scaleEffect(opticalScale)
            .frame(width: 48, height: 48, alignment: .center)
            .clipped()
    }
}

/// JAV 去白底字标：深色模式用浅色字标，浅色模式用深色字标，直接落在液态玻璃卡片上。
private struct JavMarkView: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if let image = MOMSecureImage.named( scheme == .dark ? "JavMark" : "JavMarkLight") {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .accessibilityLabel("JAV")
            } else {
                Image(systemName: "sparkles.tv.fill")
                    .font(.title2)
                    .foregroundStyle(.primary)
                    .accessibilityLabel("JAV")
            }
        }
    }
}
