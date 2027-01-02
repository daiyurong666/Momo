import SwiftUI
import UIKit
import MOMCloud
import MOMDesign

// MARK: - 列表模型

@MainActor
final class LTXHighlightsModel: ObservableObject {
    @Published var items: [LTXHighlightItem] = []
    @Published var total = 0
    @Published var linksReady = 0
    @Published var syncedAt: Int64 = 0
    @Published var isLoading = false
    @Published var isRefreshing = false
    @Published var errorMessage: String?

    private var didStart = false

    func start() async {
        guard !didStart else { return }
        didStart = true
        await load(showLoading: true)
    }

    func reload() async {
        isRefreshing = true
        defer { isRefreshing = false }
        await load(showLoading: false)
    }

    func retry() async {
        await load(showLoading: true)
    }

    private func load(showLoading: Bool) async {
        if showLoading { isLoading = true }
        defer { if showLoading { isLoading = false } }
        do {
            let page = try await LTXHighlightService.shared.list(limit: 48)
            items = page.items
            total = page.total
            linksReady = page.linksReady
            syncedAt = page.syncedAt
            errorMessage = nil
            LTXCoverCache.shared.prefetch(Array(page.items.prefix(48)).map(\.coverURL))
        } catch is CancellationError {
            // 页面切换导致的取消不视为错误。
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 列表入口页

/// 发现 → LTX高分推荐：javcosmos LTX 评分榜，封面 / 剧照 / 磁力与 ed2k。
/// owner 统一展示 `LTXLTX 无码（推荐）`，标签带 `ltx`，详情页资源按 LTX 优先顺序排列。
public struct LTXHighlightsSection: View {
    @StateObject private var model = LTXHighlightsModel()
    @Namespace private var zoomNamespace

    private let embeddedInParentNavigation: Bool
    private let parentZoomNamespace: Namespace.ID?

    public init(embeddedInParentNavigation: Bool = true, parentZoomNamespace: Namespace.ID? = nil) {
        self.embeddedInParentNavigation = embeddedInParentNavigation
        self.parentZoomNamespace = parentZoomNamespace
    }

    private var activeZoomNamespace: Namespace.ID {
        parentZoomNamespace ?? zoomNamespace
    }

    public var body: some View {
        Group {
            if embeddedInParentNavigation {
                content
                    .hidesTabBar()
            } else {
                MOMNavigationStack {
                    content
                }
                .navigationViewStyle(.stack)
            }
        }
        .task {
            await model.start()
        }
    }

    private var content: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.md) {
                    header
                    stateArea
                }
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.xs)
                .padding(.bottom, Space.xxxl)
            }
            .refreshable {
                await model.reload()
            }
        }
        .navigationTitle("LTX高分推荐")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                Text("LTX高分推荐")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                Text("共 \(model.total) 条")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 0)
            }
            Text("javcosmos 评分榜 · 封面 / 剧照 / 磁力 / ed2k")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack(spacing: 6) {
                LTXBadge(text: "owner \(LTXHighlightDefaults.owner)", foreground: .primary, background: Color.primary.opacity(0.10))
                LTXBadge(text: "tag ltx", foreground: .primary, background: Brand.accent.opacity(0.16))
                Spacer(minLength: 0)
            }
        }
        .padding(.top, Space.xs)
    }

    @ViewBuilder
    private var stateArea: some View {
        if model.isLoading && model.items.isEmpty {
            VStack(spacing: Space.sm) {
                ProgressView().controlSize(.regular)
                Text("正在读取 MOM-Cloud LTX 高分推荐…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 60)
        } else if model.items.isEmpty {
            VStack(spacing: Space.sm) {
                Image(systemName: "star.circle")
                    .font(.title.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(model.errorMessage ?? "云端暂时没有 LTX 高分推荐数据")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Text("在 MOM-Cloud 管理页「LTX 高分推荐」同步榜单后再下拉刷新。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                Button("重新加载") {
                    Task { await model.retry() }
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else {
            if let error = model.errorMessage, !error.isEmpty {
                Text("刷新失败：\(error)")
                    .font(.caption)
                    .foregroundStyle(StateColor.error)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: Space.md, alignment: .top),
                    GridItem(.flexible(), spacing: Space.md, alignment: .top)
                ],
                alignment: .leading,
                spacing: Space.lg
            ) {
                ForEach(model.items) { item in
                    let zoomID = "ltx-highlight-\(item.workID)"
                    NavigationLink {
                        LTXHighlightDetailView(item: item)
                            .momZoomDestination(id: zoomID, in: activeZoomNamespace)
                    } label: {
                        LTXHighlightCard(item: item)
                    }
                    .buttonStyle(LTXCardPressStyle())
                }
            }
        }
    }
}

// MARK: - 卡片

private struct LTXHighlightCard: View {
    let item: LTXHighlightItem

    private var resourceSummary: String {
        let resources = item.sortedResources
        guard !resources.isEmpty else { return "暂无链接" }
        if resources.contains(where: \.isMagnet) { return "磁力 / ed2k · \(resources.count) 条" }
        return "ed2k · \(resources.count) 条"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LTXCoverImage(
                urlString: item.coverURL,
                fallbackAspectRatio: 3.0 / 2.0,
                fixedAspectRatio: 3.0 / 2.0
            )
            .frame(maxWidth: .infinity)
            .aspectRatio(3.0 / 2.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
            .overlay(alignment: .topLeading) {
                if !item.scoreText.isEmpty {
                    Text("\(item.scoreText) 分")
                        .font(.caption2.weight(.heavy).monospacedDigit())
                        .foregroundStyle(Color.black.opacity(0.92))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color(hex: 0xFFD43B), in: Capsule())
                        .padding(7)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !item.stills.isEmpty {
                    LTXBadge(text: "剧照 \(item.stills.count)", foreground: .white, background: Color.black.opacity(0.58))
                        .padding(7)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            }

            HStack(spacing: 5) {
                LTXBadge(text: item.displayCode, foreground: .primary, background: Color.primary.opacity(0.08))
                LTXBadge(text: "ltx", foreground: Brand.onAccent, background: Brand.accent)
                if item.hasSubtitles {
                    LTXBadge(text: "中文字幕", foreground: .secondary, background: Color.primary.opacity(0.06))
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)

            Text(item.displayTitle)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            Text(item.ownerDisplay)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Brand.accent)
                .lineLimit(1)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(resourceSummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !item.releaseDate.isEmpty {
                    Text(item.releaseDate)
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.displayCode) \(item.displayTitle) \(item.scoreText) 分 \(item.ownerDisplay) \(resourceSummary)")
    }
}

// MARK: - 详情页

public struct LTXHighlightDetailView: View {
    @State private var item: LTXHighlightItem
    @State private var isRefreshing = false
    @State private var refreshError: String?

    public init(item: LTXHighlightItem) {
        self._item = State(initialValue: item)
    }

    public var body: some View {
        ZStack {
            LTXCoverBackdrop(urlString: item.coverURL)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    coverSection
                    titleSection
                    metadataSection
                    stillsSection
                    resourcesSection
                    footerSection
                }
                .padding(.top, Space.sm)
                .padding(.bottom, Space.xxxl)
            }
            .refreshable {
                await refresh()
            }
        }
        .navigationTitle(item.displayCode)
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .task {
            await refresh()
        }
    }

    private var sortedResources: [LTXHighlightResource] {
        item.sortedResources
    }

    private var coverSection: some View {
        LTXCoverImage(
            urlString: item.coverURL,
            fallbackAspectRatio: 3.0 / 2.0,
            fixedAspectRatio: 3.0 / 2.0
        )
        .frame(maxWidth: .infinity)
        .aspectRatio(3.0 / 2.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.hero, style: .continuous)
                .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
        }
        .shadow(color: Color.black.opacity(0.18), radius: 18, x: 0, y: 8)
        .padding(.horizontal, Space.sm)
        .accessibilityLabel("\(item.displayCode) 封面")
    }

    private var titleSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: 6) {
                LTXBadge(text: item.displayCode, foreground: .primary, background: Color.primary.opacity(0.10))
                if !item.scoreText.isEmpty {
                    LTXBadge(text: "评分 \(item.scoreText)", foreground: Color.black.opacity(0.92), background: Color(hex: 0xFFD43B))
                }
                LTXBadge(text: "ltx", foreground: Brand.onAccent, background: Brand.accent)
                Spacer(minLength: 0)
            }
            Text(item.displayTitle)
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if !item.titleJA.isEmpty && item.titleJA != item.title {
                Text(item.titleJA)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Image(systemName: "person.fill.checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.accent)
                Text("owner：\(item.ownerDisplay)")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, Space.margin)
    }

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                ForEach(item.displayTags, id: \.self) { tag in
                    LTXBadge(text: tag, foreground: .primary, background: Color.primary.opacity(0.08))
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)

            VStack(alignment: .leading, spacing: 6) {
                if !item.releaseDate.isEmpty {
                    metadataLine("发售日期", item.releaseDate)
                }
                if item.durationMinutes > 0 {
                    metadataLine("时长", "\(item.durationMinutes) 分钟")
                }
                if !item.maker.isEmpty {
                    metadataLine("制作片商", item.maker)
                }
                if !item.series.isEmpty {
                    metadataLine("系列", item.series)
                }
                if !item.actresses.isEmpty {
                    metadataLine("出演", item.actresses.joined(separator: " / "))
                }
                if !item.genres.isEmpty {
                    metadataLine("类别", item.genres.joined(separator: " · "))
                }
            }
            .padding(Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
            }
        }
        .padding(.horizontal, Space.margin)
    }

    private func metadataLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var stillsSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text("剧照")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("\(item.stills.count) 张")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if !item.rawStills.isEmpty {
                    Text("来自 javcosmos 详情页")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            if item.stills.isEmpty {
                Text("暂无剧照，稍后下拉刷新或到云端管理页同步详情。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, Space.sm)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.sm) {
                        ForEach(Array(item.stills.enumerated()), id: \.offset) { index, url in
                            LTXCoverImage(
                                urlString: url,
                                fallbackAspectRatio: 4.0 / 3.0,
                                fixedAspectRatio: 4.0 / 3.0,
                                privacyBlurEnabled: false
                            )
                            .frame(width: 220)
                            .aspectRatio(4.0 / 3.0, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous)
                                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                            }
                            .accessibilityLabel("\(item.displayCode) 剧照 \(index + 1)")
                        }
                    }
                    .padding(.vertical, 2)
                }
                .padding(.horizontal, -Space.margin)
                .padding(.horizontal, Space.margin)
            }
        }
        .padding(.horizontal, Space.margin)
    }

    private var resourcesSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text("磁力 / ed2k")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("\(sortedResources.count) 条")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Brand.accent)
                    Text("默认磁力第一顺位：LTX")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                }
                Text("owner：\(item.ownerDisplay) · tag：ltx")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Brand.accent.opacity(0.18), lineWidth: 0.5)
            }

            if let error = refreshError, !error.isEmpty {
                Text("刷新失败：\(error)")
                    .font(.caption)
                    .foregroundStyle(StateColor.error)
            }
            if let linkError = item.linkError.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty {
                Text("云端提示：\(linkError)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if sortedResources.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "link.badge.plus")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text("暂未取得磁力 / ed2k 链接")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("在 MOM-Cloud 管理页刷新该条链接后，下拉本页即可更新。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Space.lg)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            } else {
                VStack(spacing: Space.sm) {
                    ForEach(Array(sortedResources.enumerated()), id: \.element.id) { _, resource in
                        LTXHighlightResourceRow(
                            resource: resource,
                            isPrimaryMagnet: resource.link == item.primaryMagnet?.link,
                            isPrimaryEd2k: resource.link == item.primaryEd2k?.link
                        )
                    }
                }
            }
        }
        .padding(.horizontal, Space.margin)
    }

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            if let url = URL(string: item.detailURL), !item.detailURL.isEmpty {
                Link(destination: url) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.square")
                        Text("打开 javcosmos 原作品页")
                        Spacer(minLength: 0)
                    }
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, Space.md)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                }
                .buttonStyle(.momRowPress)
            }
            Text("数据来自 javcosmos LTX 专区 · MOM-Cloud 高分榜缓存")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, Space.xs)
        }
        .padding(.horizontal, Space.margin)
    }

    @MainActor
    private func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let fresh = try await LTXHighlightService.shared.item(workID: item.workID)
            item = fresh
            refreshError = nil
        } catch is CancellationError {
            // 忽略取消。
        } catch {
            refreshError = error.localizedDescription
        }
    }
}

// MARK: - 资源行

private struct LTXHighlightResourceRow: View {
    let resource: LTXHighlightResource
    let isPrimaryMagnet: Bool
    let isPrimaryEd2k: Bool

    @State private var copied = false

    private var typeBadgeText: String {
        if isPrimaryMagnet { return "默认磁力" }
        if isPrimaryEd2k { return "ed2k" }
        return resource.typeLabel
    }

    private var typeBadgeBackground: Color {
        resource.isMagnet ? Brand.accent : Color(hex: 0x1F9D55)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                LTXBadge(text: typeBadgeText, foreground: .white, background: typeBadgeBackground)
                if resource.hasLTXTag {
                    LTXBadge(text: "LTX 第一顺位", foreground: Color.black.opacity(0.92), background: Color(hex: 0xFFD43B))
                }
                if !resource.sizeText.isEmpty {
                    LTXBadge(text: resource.sizeText, foreground: .secondary, background: Color.primary.opacity(0.06))
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1)

            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(resource.ownerDisplay)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(resource.hasLTXTag ? Brand.accent : .secondary)
                    .lineLimit(1)
                if !resource.published.isEmpty {
                    Text("· \(String(resource.published.prefix(10)))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            if !resource.displayTags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(resource.displayTags, id: \.self) { tag in
                        LTXBadge(text: tag, foreground: .secondary, background: Color.primary.opacity(0.06))
                    }
                    Spacer(minLength: 0)
                }
                .lineLimit(1)
            }

            Text(resource.link)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: Space.sm) {
                Button {
                    UIPasteboard.general.string = resource.link
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        if !Task.isCancelled { copied = false }
                    }
                } label: {
                    Label(copied ? "已复制" : "复制\(resource.typeLabel)", systemImage: copied ? "checkmark.circle.fill" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(copied ? 0.10 : 0.06), in: Capsule())
                }
                .buttonStyle(.momRowPress)
                .accessibilityLabel("复制\(resource.typeLabel)链接")
                .accessibilityValue(copied ? "已复制" : "")
            }
        }
        .padding(Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(resource.hasLTXTag ? Brand.accent.opacity(0.24) : Color.primary.opacity(0.06), lineWidth: resource.hasLTXTag ? 0.8 : 0.5)
        }
        .accessibilityElement(children: .contain)
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}