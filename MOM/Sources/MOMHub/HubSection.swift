import SwiftUI
import UIKit
import Combine
import MOMDesign

/// 发现 → 订阅。由独立 `MOMHub`（hub）模块提供：只处理 JSON 订阅包。
/// 导入的黄果、Jable 等 JSON 源全部运行在 hub 自己的仓库、图片缓存与运行时里，
/// 与发现页模块中的黄果短剧等原生模块互相独立。
public struct HubSection: View {
    @StateObject private var store = HubStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showHub = false
    @State private var showImport = false
    @State private var sharePayload: SharePayload?
    @State private var pendingDelete: ImportedSubscription?
    @State private var syncingCatalog = false
    @Namespace private var zoomNamespace

    private let catalogTimer = Timer.publish(every: 180, on: .main, in: .common).autoconnect()
    private let embeddedInParentScroll: Bool
    private let parentZoomNamespace: Namespace.ID?

    public init(embeddedInParentScroll: Bool = false, parentZoomNamespace: Namespace.ID? = nil) {
        self.embeddedInParentScroll = embeddedInParentScroll
        self.parentZoomNamespace = parentZoomNamespace
    }

    private var activeZoomNamespace: Namespace.ID {
        parentZoomNamespace ?? zoomNamespace
    }

    public var body: some View {
        Group {
            if embeddedInParentScroll {
                hubContent
            } else {
                ScrollView { hubContent }
            }
        }
        .task { await syncCatalogFromPlaza() }
        .onReceive(catalogTimer) { _ in
            Task { await syncCatalogFromPlaza() }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task { await syncCatalogFromPlaza() }
            }
        }
        .onChange(of: showHub) { presented in
            if !presented {
                Task { await syncCatalogFromPlaza() }
            }
        }
        .sheet(isPresented: $showHub) {
            HubCatalogView()
                .modifier(HubSheetDetents())
        }
        .sheet(isPresented: $showImport) {
            HubImportView()
                .modifier(HubSheetDetents())
        }
        .sheet(item: $sharePayload) { payload in
            ActivityView(items: [payload.url])
        }
        .alert(item: $pendingDelete) { item in
            Alert(
                title: Text("删除「\(item.name)」？"),
                message: Text("只删除本机 hub 订阅包，不会影响源本身。"),
                primaryButton: .destructive(Text("删除")) {
                    store.delete(id: item.id)
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
    }

    private var hubContent: some View {
            VStack(alignment: .leading, spacing: Space.md) {
                actionRow

                if let notice = store.upgradeNotice {
                    upgradeNoticeCard(notice)
                }

                if !store.packages.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Hub 订阅")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("\(store.packages.count)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                        Spacer(minLength: 0)
                        if syncingCatalog {
                            ProgressView().controlSize(.small)
                        }
                        Text("hub · JSON")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.top, Space.xs)

                    LazyVStack(spacing: Space.sm) {
                        ForEach(store.packages) { item in
                            let zoomID = "hub-\(item.id)"
                            NavigationLink {
                                HubSourceScreen(subscription: item, parentZoomNamespace: activeZoomNamespace)
                                    .momZoomDestination(id: zoomID, in: activeZoomNamespace)
                            } label: {
                                sourceCard(item, zoomID: zoomID)
                            }
                            .buttonStyle(.momRowPress)
                            .contextMenu {
                                Button {
                                    if let url = try? store.shareFileURL(id: item.id) {
                                        sharePayload = SharePayload(url: url)
                                    }
                                } label: {
                                    Label("分享 JSON", systemImage: "square.and.arrow.up")
                                }
                                Button(role: .destructive) {
                                    pendingDelete = item
                                } label: {
                                    Label("删除订阅", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, Space.margin)
                }
            }
            .padding(.top, embeddedInParentScroll ? 0 : Space.sm)
            .padding(.bottom, store.packages.isEmpty ? 0 : Space.xxl)
    }

    private func sourceCard(_ item: ImportedSubscription, zoomID: String) -> some View {
        HStack(spacing: Space.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Brand.accent.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: "shippingbox.fill")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Brand.accentText)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("v\(item.version)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(item.summary.isEmpty ? item.packageFileName : item.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    Text(item.formatLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Brand.accentText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Brand.accent.opacity(0.10), in: Capsule())
                    if !item.author.isEmpty {
                        Text(item.author)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !item.tags.isEmpty {
                        Text("\(item.tags.count) 个标签")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .momZoomSource(id: zoomID, in: activeZoomNamespace, cornerRadius: Radius.card)
        .background {
            GlassCard(radius: Radius.card, padding: 0) {
                Color.clear
            }
        }
    }

    private func upgradeNoticeCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(Brand.accentText)
                .padding(.top, 1)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button {
                store.dismissUpgradeNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.momRowPress)
            .accessibilityLabel("关闭提示")
        }
        .padding(12)
        .background(Brand.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Brand.accent.opacity(0.18), lineWidth: 0.5)
        )
        .padding(.horizontal, Space.margin)
    }

    // MARK: 源广场实时更新

    @MainActor
    private func syncCatalogFromPlaza() async {
        guard !syncingCatalog, !store.packages.isEmpty else { return }
        syncingCatalog = true
        defer { syncingCatalog = false }
        do {
            let sources = try await HubCatalogClient.shared.fetchSources(key: HubCredentials.accessKey)
            guard !sources.isEmpty else { return }
            let updated = await store.synchronizeCatalog(sources)
            if updated > 0 {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        } catch {
            // 源广场不可达时保持本地订阅，不打断用户。
        }
    }

    // MARK: 顶部动作

    private var actionRow: some View {
        HStack(spacing: Space.sm) {
            actionButton(title: "订阅广场", symbol: "square.grid.2x2") {
                showHub = true
            }
            actionButton(title: "导入订阅", symbol: "plus") {
                showImport = true
            }
        }
        .padding(.horizontal, Space.margin)
    }

    private func actionButton(title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(NativeLiquidGlassButtonStyle(.regular))
    }

}

// MARK: - 页面容器

/// 所有 hub JSON 源统一进入 hub 自己的通用运行时页面；不再复用任何其他原生模块的页面或状态。
struct HubSourceScreen: View {
    let subscription: ImportedSubscription
    let parentZoomNamespace: Namespace.ID?

    var body: some View {
        if subscription.id.isEmpty {
            Text("无效订阅源")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else {
            HubSourceView(subscription: subscription, parentZoomNamespace: parentZoomNamespace)
        }
    }
}

// MARK: - Sheet 尺寸

struct HubSheetDetents: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}

// MARK: - 系统分享

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct SharePayload: Identifiable {
    let id = UUID()
    let url: URL
}