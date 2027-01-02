import SwiftUI
import MOMDesign

enum JavRankingCoverAspect {
    static let ratio: CGFloat = 800.0 / 539.0
}

extension View {
    /// 榜单入口卡片 / 按钮的 zoom 源（命名空间可选，iOS 15 自动退化为无转场）。
    @ViewBuilder
    func javRankingZoomSource(id: String, namespace: Namespace.ID?, cornerRadius: CGFloat = Radius.card) -> some View {
        if let namespace {
            self.momZoomSource(id: id, in: namespace, cornerRadius: cornerRadius)
        } else {
            self
        }
    }
}

/// 榜单页面作为 zoom 目的地：进入与退出均由系统原生 zoom 转场接管。
struct JavRankingRouteZoomModifier: ViewModifier {
    let zoomID: String?
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let zoomID, let namespace {
            content.momZoomDestination(id: zoomID, in: namespace)
        } else {
            content
        }
    }
}

struct JavRankingZoomModifier: ViewModifier {
    let item: JavItem
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let namespace {
            content.momZoomDestination(id: "jav-\(item.id)", in: namespace)
        } else {
            content
        }
    }
}

struct JavRankingDetailLink: View {
    let video: JavRankingVideo
    let namespace: Namespace.ID?
    @Namespace private var zoomNamespace

    var body: some View {
        let item = video.javItem
        JavDetailView(item: item)
            .modifier(JavRankingZoomModifier(item: item, namespace: namespace ?? zoomNamespace))
    }
}

struct JavRankingBadge: View {
    let text: String
    var foreground: Color = .primary
    var background: Color = Color.primary.opacity(0.08)
    var border: Color? = nil

    var body: some View {
        Text(text)
            .momScaledFont(11, weight: .semibold, maxScale: 1.4)
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(background, in: Capsule())
            .overlay {
                if let border {
                    Capsule().stroke(border, lineWidth: 0.6)
                }
            }
    }
}

struct JavRankingFilterChip: View {
    let title: String
    let selected: Bool
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 8
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .momScaledFont(14, weight: selected ? .semibold : .medium, maxScale: 1.7)
                .lineLimit(1)
                .foregroundStyle(selected ? Brand.onAccent : Color.primary)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .contentShape(Capsule())
                .modifier(JavSelectedCapsule(selected: selected))
        }
        .buttonStyle(JavPressStyle(scale: 0.95))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct JavRankingStateView: View {
    let icon: String
    let title: String
    let message: String
    var retryTitle: String? = nil
    var retry: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        VStack(spacing: Space.md) {
            Image(systemName: icon)
                .momScaledFont(30, weight: .semibold)
                .foregroundStyle(Brand.accentText)
                .frame(width: 64, height: 64)
                .modifier(JavGlassCircle())
                .scaleEffect(appeared || reduceMotion ? 1 : 0.92)
                .opacity(appeared ? 1 : 0)
            Text(title)
                .momScaledFont(17, weight: .semibold)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
            Text(message)
                .momScaledFont(14, weight: .regular)
                .foregroundStyle(TextColor.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let retryTitle, let retry {
                Button(action: retry) {
                    Text(retryTitle)
                        .momScaledFont(15, weight: .semibold)
                        .foregroundStyle(Brand.onAccentControl)
                        .padding(.horizontal, Space.lg)
                        .padding(.vertical, 11)
                        .modifier(JavGlassPrimaryButton())
                }
                .buttonStyle(JavPressStyle(scale: 0.96))
                .padding(.top, Space.xxs)
            }
        }
        .padding(.horizontal, Space.xl)
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity)
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(Motion.contentFade) { appeared = true }
            }
        }
    }
}

struct JavRankingLoadingView: View {
    let title: String

    var body: some View {
        VStack(spacing: Space.md) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(Brand.accent)
                .scaleEffect(1.15)
            Text(title)
                .momScaledFont(14, weight: .medium)
                .foregroundStyle(TextColor.secondary)
        }
        .padding(.vertical, 64)
        .frame(maxWidth: .infinity)
    }
}

struct JavRankingSectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var moreHref: String? = nil
    var zoomNamespace: Namespace.ID? = nil
    var zoomSourceID: String? = nil

    private var effectiveZoomSourceID: String {
        zoomSourceID ?? "javrank-more-\(moreHref ?? title)"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .momScaledFont(19, weight: .bold, maxScale: 1.8)
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .momScaledFont(12.5, weight: .regular)
                        .foregroundStyle(TextColor.secondary)
                }
            }
            Spacer(minLength: Space.xs)
            if let moreHref, let route = JavRankingRoute.from(href: moreHref) {
                let sourceID = effectiveZoomSourceID
                NavigationLink(destination: JavRankingRouteView(route: route, zoomNamespace: zoomNamespace, zoomID: sourceID)) {
                    HStack(spacing: 3) {
                        Text("更多")
                            .momScaledFont(13.5, weight: .semibold)
                        Image(systemName: "chevron.right")
                            .momScaledFont(11, weight: .semibold, maxScale: 1.4)
                    }
                    .foregroundStyle(Brand.accentText)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                    .javRankingZoomSource(id: sourceID, namespace: zoomNamespace, cornerRadius: 10)
                }
                .buttonStyle(JavPressStyle(scale: 0.94))
            }
        }
    }
}

// MARK: - 影片卡片

struct JavRankingVideoCard: View {
    let video: JavRankingVideo
    var rank: Int? = nil
    var zoomNamespace: Namespace.ID? = nil
    var showActorLinks: Bool = true

    private var zoomID: String { "jav-\(video.javItem.id)" }

    @ViewBuilder
    private var coverBase: some View {
        ZStack {
            JavCoverImage(
                urlString: video.coverUrl ?? "",
                source: .javranking,
                contentMode: .fit,
                adaptsToOriginalAspect: true,
                fallbackAspectRatio: JavRankingCoverAspect.ratio
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if video.has4k == true {
                JavRankingBadge(text: "4K", foreground: Brand.onAccent, background: Brand.accent)
                    .padding(7)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
    }

    @ViewBuilder
    private var cover: some View {
        if let zoomNamespace {
            coverBase
                .momZoomSource(id: zoomID, in: zoomNamespace, cornerRadius: Radius.thumb)
        } else {
            coverBase
        }
    }

    /// 封面标签全部移到封面下方展示，仅 4K 保留在封面右上角。
    private var coverTags: [JavRankingCardTag] {
        var tags: [JavRankingCardTag] = []
        if let rank {
            tags.append(JavRankingCardTag(
                id: "rank",
                text: "#\(rank)",
                foreground: Brand.onAccent,
                background: Brand.accent
            ))
        }
        if let code = video.code, !code.isEmpty {
            tags.append(JavRankingCardTag(
                id: "code",
                text: code,
                foreground: .primary,
                background: Color.primary.opacity(0.08)
            ))
        }
        if video.hasLtx == true {
            tags.append(JavRankingCardTag(
                id: "ltx",
                text: "LTX",
                foreground: .primary,
                background: Color.primary.opacity(0.08)
            ))
        }
        if video.hasSub == true {
            tags.append(JavRankingCardTag(
                id: "sub",
                text: "中字",
                foreground: .primary,
                background: Color.primary.opacity(0.08)
            ))
        }
        if video.scoreValue > 0 {
            tags.append(JavRankingCardTag(
                id: "score",
                text: "\(video.scoreValue) 分",
                foreground: Brand.accentText,
                background: Brand.accent.opacity(0.12)
            ))
        }
        return tags
    }

    private var metaLine: String {
        var parts: [String] = []
        if let date = video.releaseDate, !date.isEmpty { parts.append(date) }
        if let firstActress = video.femaleActorLinks.first?.name, !firstActress.isEmpty {
            parts.append(firstActress)
        } else if let scope = video.scope, !scope.isEmpty {
            parts.append(Self.scopeLabel(scope))
        }
        return parts.joined(separator: " · ")
    }

    private static func scopeLabel(_ scope: String) -> String {
        switch scope {
        case "uncensored": return "无码"
        case "fc2": return "FC2"
        case "western": return "欧美"
        case "censored": return "有码"
        default: return scope
        }
    }

    var body: some View {
        let actresses = video.femaleActorLinks
        VStack(alignment: .leading, spacing: 7) {
            NavigationLink(destination: JavRankingDetailLink(video: video, namespace: zoomNamespace)) {
                VStack(alignment: .leading, spacing: 7) {
                    cover
                    let tags = coverTags
                    if !tags.isEmpty {
                        JavRankingTagFlow(tags: tags)
                    }
                    Text(video.displayTitle)
                        .momScaledFont(14, weight: .semibold, maxScale: 1.7)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !metaLine.isEmpty {
                        Text(metaLine)
                            .momScaledFont(11.5, weight: .regular, maxScale: 1.5)
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(JavPressStyle(scale: 0.97))
            .accessibilityLabel("\(video.displayTitle)，评分 \(video.scoreValue)")

            if showActorLinks, !actresses.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(actresses.prefix(3)) { actor in
                            if !actor.slug.isEmpty {
                                NavigationLink(destination: JavActorDetailView(slug: actor.slug, name: actor.name, zoomNamespace: zoomNamespace)) {
                                    Text(actor.name)
                                        .momScaledFont(11.5, weight: .medium, maxScale: 1.5)
                                        .lineLimit(1)
                                        .foregroundStyle(Brand.accentText)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Brand.accent.opacity(0.10), in: Capsule())
                                }
                                .buttonStyle(JavPressStyle(scale: 0.94))
                            } else {
                                Text(actor.name)
                                    .momScaledFont(11.5, weight: .medium, maxScale: 1.5)
                                    .lineLimit(1)
                                    .foregroundStyle(TextColor.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                        }
                    }
                }
                .frame(height: 26)
            }
        }
    }
}

// MARK: - 封面下方标签流式布局

private struct JavRankingCardTag: Identifiable {
    let id: String
    let text: String
    let foreground: Color
    let background: Color
}

private struct JavRankingTagFlow: View {
    let tags: [JavRankingCardTag]

    var body: some View {
        if #available(iOS 16.0, *) {
            JavRankingTagLayout(spacing: 4) {
                ForEach(tags) { tag in
                    JavRankingBadge(text: tag.text, foreground: tag.foreground, background: tag.background)
                }
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(tags) { tag in
                        JavRankingBadge(text: tag.text, foreground: tag.foreground, background: tag.background)
                    }
                }
            }
        }
    }
}

@available(iOS 16.0, *)
private struct JavRankingTagLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            usedWidth = max(usedWidth, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - 分页条

struct JavRankingPagination: View {
    @Binding var page: Int
    let totalPages: Int
    var totalCount: Int? = nil
    var pageSize: Int = 20
    var scrollProxy: ScrollViewProxy? = nil
    var scrollAnchorID: String = "jav-ranking-top"
    var onChange: ((Int) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showJumpSheet = false
    @State private var jumpText = ""
    @FocusState private var jumpFocused: Bool

    private var safeTotalPages: Int { max(1, totalPages) }
    private var safePage: Int { min(max(1, page), safeTotalPages) }

    private var pageNumbers: [Int] {
        let total = safeTotalPages
        let current = safePage
        if total <= 7 { return Array(1...total) }
        var result: [Int] = [1]
        let start = max(2, current - 1)
        let end = min(total - 1, current + 1)
        if start > 2 { result.append(-1) }
        if start <= end { result.append(contentsOf: start...end) }
        if end < total - 1 { result.append(-1) }
        result.append(total)
        var unique: [Int] = []
        for value in result where !unique.contains(value) { unique.append(value) }
        return unique
    }

    private var summaryText: String {
        if let totalCount, totalCount > 0 {
            return "第 \(safePage) / \(safeTotalPages) 页 · 共 \(totalCount) 项"
        }
        return "第 \(safePage) / \(safeTotalPages) 页"
    }

    private func go(_ target: Int) {
        let clamped = min(max(1, target), safeTotalPages)
        guard clamped != page else { return }
        if let scrollProxy {
            DispatchQueue.main.async {
                scrollProxy.momScrollToTop(scrollAnchorID, reduceMotion: reduceMotion)
            }
        }
        page = clamped
        onChange?(clamped)
    }

    var body: some View {
        VStack(spacing: Space.sm) {
            Text(summaryText)
                .momScaledFont(12.5, weight: .medium)
                .foregroundStyle(TextColor.secondary)

            HStack(spacing: Space.xs) {
                Button {
                    go(safePage - 1)
                } label: {
                    PaginationArrowLabel(icon: "chevron.left", title: "上一页")
                }
                .buttonStyle(JavPressStyle(scale: 0.95))
                .disabled(safePage <= 1)
                .opacity(safePage <= 1 ? 0.4 : 1)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(pageNumbers.enumerated()), id: \.offset) { _, number in
                            if number < 0 {
                                Text("…")
                                    .momScaledFont(13, weight: .semibold)
                                    .foregroundStyle(TextColor.secondary)
                                    .frame(width: 22)
                            } else {
                                Button {
                                    go(number)
                                } label: {
                                    Text("\(number)")
                                        .momScaledFont(13, weight: number == safePage ? .bold : .medium, maxScale: 1.5)
                                        .foregroundStyle(number == safePage ? Brand.onAccent : Color.primary)
                                        .frame(minWidth: 32)
                                        .frame(height: 34)
                                        .padding(.horizontal, 2)
                                        .modifier(JavSelectedCapsule(selected: number == safePage))
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(JavPressStyle(scale: 0.93))
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
                .frame(maxWidth: .infinity)

                Button {
                    go(safePage + 1)
                } label: {
                    PaginationArrowLabel(icon: "chevron.right", title: "下一页")
                }
                .buttonStyle(JavPressStyle(scale: 0.95))
                .disabled(safePage >= safeTotalPages)
                .opacity(safePage >= safeTotalPages ? 0.4 : 1)
            }

            if safeTotalPages > 7 {
                Button {
                    jumpText = ""
                    showJumpSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "number")
                            .momScaledFont(11, weight: .semibold, maxScale: 1.4)
                        Text("跳转到指定页")
                            .momScaledFont(13, weight: .medium)
                    }
                    .foregroundStyle(Brand.accentText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .modifier(JavGlassCapsule())
                }
                .buttonStyle(JavPressStyle(scale: 0.95))
            }
        }
        .padding(.vertical, Space.md)
        .sheet(isPresented: $showJumpSheet) {
            jumpSheet
        }
    }

    private var jumpSheet: some View {
        VStack(spacing: Space.md) {
            Capsule()
                .fill(Color.primary.opacity(0.22))
                .frame(width: 36, height: 5)
                .padding(.top, 10)
            Text("跳转页码")
                .momScaledFont(18, weight: .bold)
            Text("请输入 1 – \(safeTotalPages) 之间的页码")
                .momScaledFont(13, weight: .regular)
                .foregroundStyle(TextColor.secondary)
            HStack(spacing: Space.sm) {
                TextField("页码", text: $jumpText)
                    .keyboardType(.numberPad)
                    .focused($jumpFocused)
                    .momScaledFont(17, weight: .semibold)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Space.md)
                    .frame(height: 46)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .onSubmit { submitJump() }
                Button("跳转") { submitJump() }
                    .momScaledFont(15, weight: .semibold)
                    .foregroundStyle(Brand.onAccentControl)
                    .padding(.horizontal, Space.lg)
                    .frame(height: 46)
                    .modifier(JavGlassPrimaryButton())
                    .buttonStyle(JavPressStyle(scale: 0.95))
            }
            .padding(.horizontal, Space.lg)
            Button("取消") { showJumpSheet = false }
                .momScaledFont(14, weight: .medium)
                .foregroundStyle(TextColor.secondary)
                .padding(.vertical, Space.xs)
                .buttonStyle(JavPressStyle(scale: 0.95))
            Spacer(minLength: 0)
        }
        .padding(.bottom, Space.lg)
        .javSheetDetents(height: 240)
        .onAppear { jumpFocused = true }
    }

    private func submitJump() {
        let trimmed = jumpText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = Int(trimmed) else { return }
        showJumpSheet = false
        go(target)
    }
}

private struct PaginationArrowLabel: View {
    let icon: String
    let title: String

    var body: some View {
        HStack(spacing: 2) {
            if icon == "chevron.left" {
                Image(systemName: icon).momScaledFont(11, weight: .bold, maxScale: 1.4)
            }
            Text(title)
                .momScaledFont(12.5, weight: .semibold, maxScale: 1.4)
                .lineLimit(1)
            if icon == "chevron.right" {
                Image(systemName: icon).momScaledFont(11, weight: .bold, maxScale: 1.4)
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 9)
        .frame(height: 34)
        .modifier(JavGlassCapsule())
        .contentShape(Capsule())
    }
}

// MARK: - iOS 15 兼容的 Sheet 高度

private struct JavSheetDetentsModifier: ViewModifier {
    let height: CGFloat?
    let large: Bool

    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            if let height {
                content
                    .presentationDetents([.height(height)])
                    .presentationDragIndicator(.hidden)
            } else if large {
                content.presentationDetents([.large])
            } else {
                content
            }
        } else {
            content
        }
    }
}

extension View {
    func javSheetDetents(height: CGFloat? = nil, large: Bool = false) -> some View {
        modifier(JavSheetDetentsModifier(height: height, large: large))
    }
}
