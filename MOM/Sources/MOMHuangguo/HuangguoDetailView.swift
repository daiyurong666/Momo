import SwiftUI
import UIKit
import MOMDesign

// MARK: - 详情
struct HGDetailView: View {
    @StateObject private var store: HGDetailStore
    @Namespace private var zoomNamespace
    @State private var episodesExpanded = false
    @State private var expandedSynopsis = false

    init(item: HGItem) {
        _store = StateObject(wrappedValue: HGDetailStore(item: item))
    }

    var body: some View {
        ZStack {
            HGBlurredCoverBackground(remote: store.item.coverRemote)
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.md) {
                        hero
                        actionRow
                            .padding(.horizontal, Space.margin)
                        if let lineStatus = store.lineStatus {
                            Text(lineStatus)
                                .font(.caption2)
                                .foregroundStyle(TextColor.secondary)
                                .padding(.horizontal, Space.margin)
                        }
                        tagRow
                            .padding(.horizontal, Space.margin)
                        synopsis
                            .padding(.horizontal, Space.margin)
                        episodeSection
                            .padding(.horizontal, Space.margin)
                    }
                    .padding(.bottom, Space.xxl)
                }
            }
        }
        .navigationTitle(store.item.title.isEmpty ? "黄果短剧" : store.item.title)
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .task { await store.load() }
        .momZoomNavigation(item: $store.playback) { request in
            HGPlayerView(
                videoID: request.videoID,
                title: request.title,
                episode: request.episode,
                totalEpisodes: request.totalEpisodes,
                autoNext: store.autoNext,
                preparedPlan: request.preparedPlan
            )
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            .momZoomDestination(id: "hg-player", in: zoomNamespace)
            .momZoomFullScreenChrome()
        }
        .overlay(alignment: .bottom) {
            if let toast = store.toast {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, Space.md)
                    .padding(.vertical, Space.xs)
                    .background(.black.opacity(0.74), in: Capsule())
                    .padding(.bottom, Space.lg)
            }
        }
    }

    // MARK: 顶栏

    // MARK: Hero

    private var hero: some View {
        VStack(spacing: Space.sm) {
            ZStack {
                HGPosterImage(remote: store.item.coverRemote)
                    .frame(width: 244, height: 366)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.hero, style: .continuous)
                            .stroke(Color.primary.opacity(0.1), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.18), radius: 24, x: 0, y: 12)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 20)

            Text(store.item.title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, Space.margin)

            HStack(spacing: Space.xs) {
                if !store.item.scoreText.isEmpty {
                    Label(store.item.scoreText, systemImage: "star.fill")
                        .foregroundStyle(Brand.accentText)
                }
                if !store.item.episodeText.isEmpty {
                    Text(store.item.episodeText)
                }
                Text(store.item.statusText)
                if !store.item.releaseDate.isEmpty {
                    Text(store.item.releaseDate)
                }
            }
            .font(.caption)
            .foregroundStyle(TextColor.secondary)
        }
    }

    private var actionRow: some View {
        HStack(spacing: Space.sm) {
            Button {
                store.play()
            } label: {
                HStack(spacing: Space.xs) {
                    if store.isPreparingPlayback {
                        ProgressView()
                            .tint(accentLabel)
                    } else {
                        Image(systemName: "play.fill")
                            .momScaledFont(15, weight: .bold)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(store.isPreparingPlayback ? "准备中…" : "播放")
                            .font(.headline)
                            .multilineTextAlignment(.leading)
                        Text(store.resumeText.isEmpty ? "第 \(store.selectedEpisode) 集" : "继续 \(store.resumeText)")
                            .font(.caption2)
                            .opacity(0.82)
                            .multilineTextAlignment(.leading)
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(accentLabel)
                .padding(.horizontal, Space.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 54)
                .modifier(HGAccentGlassCapsule())
            }
            .buttonStyle(HGPressStyle())
            .momZoomCapsuleSource(id: "hg-player", in: zoomNamespace, height: 54)
            .disabled(store.isLoading || store.isPreparingPlayback)
            .accessibilityLabel(store.isPreparingPlayback ? "准备中" : "播放")

            actionCircle(
                icon: store.isLiked ? "heart.fill" : "heart",
                label: "喜欢",
                active: store.isLiked
            ) {
                Task { await store.toggleLike() }
            }

            episodeSettingsMenu
        }
        .disabled(store.actionBusy)
    }

    /// 原顶部工具栏的「选集正倒序 / 自动下一集」设置：迁移到播放行喜欢右侧，使用齿轮图标。
    private var episodeSettingsMenu: some View {
        Menu {
            Button {
                store.toggleEpisodeOrder()
            } label: {
                Label("选集 \(store.ascending ? "正序" : "倒序")", systemImage: "arrow.up.arrow.down")
            }

            Button {
                store.toggleAutoNext()
            } label: {
                Label(
                    "自动下一集 \(store.autoNext ? "开" : "关")",
                    systemImage: store.autoNext ? "checkmark.circle.fill" : "circle"
                )
            }
        } label: {
            Image(systemName: "gearshape")
                .momScaledFont(18, weight: .semibold)
                .foregroundStyle(Color.primary)
                .frame(width: 48, height: 48)
                .modifier(HGGlassCircle())
        }
        .accessibilityLabel("选集与自动下一集设置")
    }

    private func actionCircle(icon: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .momScaledFont(18, weight: .semibold)
                .foregroundStyle(active ? Brand.accentText : Color.primary)
                .frame(width: 48, height: 48)
                .modifier(HGGlassCircle())
        }
        .buttonStyle(HGPressStyle())
        .accessibilityLabel(label)
    }

    private var tagRow: some View {
        HGTagWrap(tags: store.item.tags)
    }

    private var synopsis: some View {
        VStack(alignment: .leading, spacing: 4) {
            if store.isLoading {
                ProgressView().tint(Brand.accentText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let error = store.errorText {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                Button("重试") { Task { await store.retry() } }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Brand.accentText)
                    .buttonStyle(HGPressStyle())
            } else if !store.item.synopsis.isEmpty {
                Text(store.item.synopsis)
                    .font(.subheadline)
                    .foregroundStyle(TextColor.secondary)
                    .lineSpacing(2)
                    .lineLimit(expandedSynopsis ? nil : 3)
                if store.item.synopsis.count > 60 {
                    Button(expandedSynopsis ? "收起" : "展开") {
                        withAnimation(Motion.standard) { expandedSynopsis.toggle() }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Brand.accentText)
                    .buttonStyle(HGPressStyle())
                }
            }
        }
    }

    // MARK: 选集

    /// 液态玻璃框内 4 列纯文字集数网格：最多 3 行（12 集），超出后展开全部；点击即播放，不再弹出选集 Sheet。
    private var episodeSection: some View {
        let visibleEpisodes = episodesExpanded ? store.orderedEpisodes : Array(store.orderedEpisodes.prefix(12))
        let hasMore = store.orderedEpisodes.count > 12
        return VStack(alignment: .leading, spacing: Space.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text(store.episodes.count > 1 ? "选集 · 共\(store.episodes.count)集" : "选集")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                if hasMore {
                    Text(episodesExpanded ? "已展开全部" : "最多显示 3 行")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                }
            }

            if store.episodes.isEmpty, !store.isLoading {
                Text("该剧集暂未返回分集")
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                    .padding(.vertical, Space.sm)
            } else {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4),
                    spacing: 8
                ) {
                    ForEach(visibleEpisodes) { episode in
                        episodeCard(episode)
                    }
                }

                if hasMore {
                    Button {
                        withAnimation(Motion.control) {
                            episodesExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(episodesExpanded ? "收起" : "展开全部 \(store.orderedEpisodes.count) 集")
                            Image(systemName: episodesExpanded ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold))
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Brand.accentText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HGPressStyle())
                    .accessibilityLabel(episodesExpanded ? "收起选集" : "展开全部选集")
                }
            }
        }
        .padding(Space.sm)
        .modifier(HGGlassCardModifier())
    }

    private func episodeCard(_ episode: HGEpisode) -> some View {
        let selected = episode.number == store.selectedEpisode
        return Button {
            withAnimation(Motion.press) { store.selectEpisode(episode) }
            store.play(episode: episode.number)
        } label: {
            Text("第 \(episode.number) 集")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(selected ? Brand.onAccentControl : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? Brand.accentControl : Color.primary.opacity(0.055))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(selected ? Brand.accent : Color.primary.opacity(0.08), lineWidth: selected ? 1.2 : 0.5)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(HGPressStyle())
        .accessibilityLabel("第 \(episode.number) 集")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var accentLabel: Color {
        Brand.onAccentControl
    }
}

// MARK: - 标签换行
private struct HGTagWrap: View {
    let tags: [String]
    @Environment(\.colorScheme) private var scheme
    @State private var width: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    ForEach(row, id: \.self) { tag in
                        Text(tag)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.primary.opacity(0.88))
                            .lineLimit(1)
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .background(
                                Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.12 : 0.07))
                            )
                            .overlay(
                                Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                            )
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { width = proxy.size.width }
                    .onChange(of: proxy.size.width) { width = $0 }
            }
        )
    }

    private var rows: [[String]] {
        guard width > 1 else { return tags.map { [$0] } }
        var result: [[String]] = []
        var current: [String] = []
        var used: CGFloat = 0
        let font = UIFont.preferredFont(forTextStyle: .caption1)
        for tag in tags {
            let textWidth = (tag as NSString).size(withAttributes: [.font: font]).width + 18
            let next = used + (current.isEmpty ? 0 : 6) + textWidth
            if !current.isEmpty, next > width {
                result.append(current)
                current = [tag]
                used = textWidth
            } else {
                current.append(tag)
                used = next
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

// MARK: - 封面高斯模糊背景
private struct HGBlurredCoverBackground: View {
    let remote: String

    @Environment(\.colorScheme) private var scheme
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                DetailBackground()

                if let image, !privacyMode {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .blur(radius: 44)
                        .scaleEffect(1.10)
                }

                Rectangle()
                    .fill(Color(uiColor: .systemBackground))
                    .opacity(scheme == .dark ? 0.52 : 0.64)

                Rectangle()
                    .fill(.ultraThinMaterial)
                    .opacity(0.22)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: remote) {
            image = await HGImageLoader.shared.image(for: remote)
        }
    }
}

// MARK: - 原生液态玻璃主按钮（冷启动随机强调色）

private struct HGAccentGlassCapsule: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Capsule().fill(Brand.accentControl))
                .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(Brand.accentControl).interactive(), in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .background(Capsule().fill(Brand.accentControl.opacity(0.92)))
                .overlay(Capsule().stroke(Color.white.opacity(0.20), lineWidth: 0.5))
        }
    }
}

// MARK: - 玻璃卡片
struct HGGlassCardModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
        if reduceTransparency {
            content
                .background(shape.fill(scheme == .dark ? Color(hex: 0x1E1E24) : .white))
                .overlay(shape.stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
