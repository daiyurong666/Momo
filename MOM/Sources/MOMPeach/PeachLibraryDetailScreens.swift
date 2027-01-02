import SwiftUI
import UIKit
import PhotosUI
import MOMDesign

// MARK: - 原生模糊背景（5.1 UIVisualEffectView 暗色模糊，覆盖底层页面含 TabBar）

public struct PeachBlurBackdrop: UIViewRepresentable {
    public var style: UIBlurEffect.Style

    public init(style: UIBlurEffect.Style = .systemUltraThinMaterialDark) {
        self.style = style
    }

    public func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
        view.isUserInteractionEnabled = false
        return view
    }

    public func updateUIView(_ uiView: UIVisualEffectView, context: Context) {
        uiView.effect = UIBlurEffect(style: style)
    }
}

// MARK: - 5.1 媒体库详情页（对齐 PeachSharedDetailViewController+Layout/Actions/Artwork）

public struct PeachDetailView: View {
    let itemID: String
    public init(itemID: String) { self.itemID = itemID }
    @StateObject private var library = PeachLibraryStore.shared
    @StateObject private var pipeline = PeachPipelineService.shared
    @State private var showPlayer = false
    @State private var showCoverEditor = false
    @State private var showManualSearch = false
    @State private var recognitionMessage = ""
    @State private var viewingStill: StillViewerItem?
    @Namespace private var zoomNamespace

    public var body: some View {
        ZStack {
            // 推入首帧先给稳定底色，封面模糊图异步解码完成后再替换，避免转场中闪白/闪黑。
            Color.black.ignoresSafeArea()
            if let item = library.item(for: itemID) {
                PeachCoverBlurBackdrop(localPath: item.effectivePosterPath, remoteURL: item.effectiveRemotePosterURLString)
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.md) {
                        heroCover(item)
                        titleBlock(item)
                        actionRow(item)
                        quickActionRow(item)
                        if !tagList(item).isEmpty { tagRow(item) }
                        if !item.metadata.plot.isEmpty { synopsisBlock(item) }
                        artworkSection(item)
                        collectionSection(item)
                        metadataCard(item)
                        sourceCard(item)
                        if item.record.source == .local { recognitionBlock(item) }
                    }
                    .padding(.bottom, Space.xxl)
                }
                .momZoomNavigation(isPresented: $showPlayer) {
                    PeachPlayerView(item: item)
                        .momZoomDestination(id: "peach-player", in: zoomNamespace)
                        .momZoomFullScreenChrome()
                }
                .fullScreenCover(isPresented: $showCoverEditor) {
                    PeachCoverCropView(item: item)
                }
                .sheet(isPresented: $showManualSearch) {
                    PeachManualScrapeView(record: item.record, prefilledQuery: prefilledQuery(item), onFinished: {})
                }
                .momZoomNavigation(item: $viewingStill) { still in
                    PeachStillViewer(still: still)
                        .momZoomDestination(id: still.sourceID, in: zoomNamespace)
                        .momZoomFullScreenChrome()
                }
            } else {
                DynamicBackground().ignoresSafeArea()
                VStack(spacing: Space.sm) {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(TextColor.secondary)
                    Text("条目不存在")
                        .foregroundStyle(TextColor.secondary)
                }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .task(id: "\(itemID)|\(library.item(for: itemID)?.needsMetadataHydration ?? false)") {
            guard let item = library.item(for: itemID), item.needsMetadataHydration, item.record.isSTRMIndexOnly else { return }
            pipeline.hydrateIndexItemIfNeeded(recordID: itemID)
        }
    }

    // MARK: 封面 Hero（5.1：封面预模糊铺底 + 0.55 宽 × 1.45 高竖版居中 + 三开关自动裁切）

    private func heroCover(_ item: PeachLibraryItem) -> some View {
        GeometryReader { geo in
            let coverWidth = min(geo.size.width * 0.55, 240)
            let coverHeight = coverWidth * 1.45
            ZStack {
                PeachPosterImage(
                    localPath: item.effectivePosterPath,
                    remoteURL: item.effectiveRemotePosterURLString,
                    cornerRadius: 10,
                    autoCrop: item.autoCropEnabled,
                    trimBlackBars: true,
                    wideDVD: true,
                    aspectRatio: 0.69
                )
                .frame(width: coverWidth, height: coverHeight)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: Color.black.opacity(0.35), radius: 22, y: 12)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .frame(height: 390)
    }

    private func titleBlock(_ item: PeachLibraryItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(item.metadata.title.isEmpty ? item.record.name : item.metadata.title)
                .font(.title2.weight(.bold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(subtitleLine(item))
                .font(.subheadline)
                .foregroundStyle(TextColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.sm) {
                if !item.metadata.rating.isEmpty {
                    statPill("star.fill", "\(item.metadata.rating) 分", color: Color(hex: 0xF5B33F))
                }
                if item.metadata.duration > 0 {
                    statPill("clock", durationText(item.metadata.duration), color: TextColor.secondary)
                }
                if !item.metadata.releaseDate.isEmpty {
                    statPill("calendar", item.metadata.releaseDate, color: TextColor.secondary)
                }
            }
        }
        .padding(.horizontal, 18)
    }

    private func subtitleLine(_ item: PeachLibraryItem) -> String {
        var parts: [String] = []
        let code = displayCode(item)
        if !code.isEmpty { parts.append(code) }
        let actors = item.metadata.actorNames
        if !actors.isEmpty { parts.append(actors.prefix(3).joined(separator: " / ")) }
        if !item.metadata.studio.isEmpty { parts.append(item.metadata.studio) }
        return parts.joined(separator: " · ")
    }

    private func statPill(_ symbol: String, _ text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.caption2.weight(.semibold))
            Text(text).font(.caption.weight(.medium)).lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
    }

    // MARK: 动作按钮（5.1：播放宽按钮 + 心形喜欢 + 下载位由手动裁切替代）

    private func actionRow(_ item: PeachLibraryItem) -> some View {
        HStack(spacing: 10) {
            if item.record.isSTRMIndexOnly {
                // STRM 仅索引条目不提供播放入口，避免误把 .strm 当本地/115 视频交给播放器。
                HStack(spacing: 6) {
                    Image(systemName: item.needsMetadataHydration ? "arrow.triangle.2.circlepath" : "doc.text")
                    Text(item.needsMetadataHydration ? "仅索引 · 正在读取产物" : "仅索引 · 不提供播放")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(TextColor.secondary)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 48)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
                .accessibilityLabel("STRM 仅索引条目，不提供播放")
            } else {
                Button {
                    showPlayer = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                        Text("播放")
                    }
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Brand.onAccentControl)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 48)
                    .background(Capsule().fill(Brand.accentControl))
                    .contentShape(Capsule())
                }
                .buttonStyle(.momRowPress)
                .momZoomCapsuleSource(id: "peach-player", in: zoomNamespace, height: 48)
                .disabled(playDisabled(item))
                .opacity(playDisabled(item) ? 0.45 : 1)
            }

            Button {
                _ = library.toggleFavorite(recordID: item.id)
            } label: {
                Image(systemName: item.isFavorite ? "heart.fill" : "heart")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(item.isFavorite ? Color.red : Color.primary)
                    .frame(width: 48, height: 48)
                    .modifier(PeachGlassPillModifier())
            }
            .buttonStyle(.momRowPress)
            .accessibilityLabel(item.isFavorite ? "取消收藏" : "收藏影片")
            .accessibilityValue(item.isFavorite ? "已喜欢" : "未喜欢")

            Button {
                showCoverEditor = true
            } label: {
                Image(systemName: "photo.badge.plus")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 48, height: 48)
                    .modifier(PeachGlassPillModifier())
            }
            .buttonStyle(.momRowPress)
            .accessibilityLabel("编辑封面")
        }
        .padding(.horizontal, 18)
    }

    private func quickActionRow(_ item: PeachLibraryItem) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    showManualSearch = true
                } label: {
                    quickPill("magnifyingglass", "手动搜索", disabled: pipeline.progress.running)
                }
                .buttonStyle(.momRowPress)
                .disabled(pipeline.progress.running)

                Button {
                    pipeline.retry(record: item.record)
                } label: {
                    quickPill("arrow.clockwise", "重新刮削", disabled: pipeline.progress.running)
                }
                .buttonStyle(.momRowPress)
                .disabled(pipeline.progress.running)

                Button {
                    _ = library.setAutoCropEnabled(!item.autoCropEnabled, recordID: item.id)
                } label: {
                    quickPill("crop", item.autoCropEnabled ? "自动裁切：开" : "自动裁切：关", disabled: false)
                }
                .buttonStyle(.momRowPress)
                .accessibilityLabel("DVD 自动裁切开关")
                .accessibilityValue(item.autoCropEnabled ? "已开启" : "已关闭")

                if !item.coverPath.isEmpty, FileManager.default.fileExists(atPath: item.coverPath) {
                    Button {
                        _ = library.restoreOriginalCover(recordID: item.id)
                    } label: {
                        quickPill("arrow.uturn.backward", "恢复原封面", disabled: false)
                    }
                    .buttonStyle(.momRowPress)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 2)
        }
    }

    private func quickPill(_ symbol: String, _ text: String, disabled: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.caption.weight(.semibold))
            Text(text).font(.caption.weight(.semibold))
        }
        .foregroundStyle(disabled ? TextColor.secondary : Color.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .modifier(PeachGlassPillModifier())
        .opacity(disabled ? 0.55 : 1)
    }

    // MARK: 标签 / 简介

    private func tagList(_ item: PeachLibraryItem) -> [String] {
        var values = item.metadata.tags
        for extra in item.metadata.genreList where !values.contains(extra) { values.append(extra) }
        return values
    }

    private func tagRow(_ item: PeachLibraryItem) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(tagList(item), id: \.self) { tag in
                    Text(tag)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
            }
            .padding(.horizontal, 18)
        }
    }

    private func synopsisBlock(_ item: PeachLibraryItem) -> some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: 6) {
                Text("简介")
                    .font(.subheadline.weight(.semibold))
                Text(item.metadata.plot)
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 18)
    }

    // MARK: 剧照（5.1 artwork 横滑 + 全屏查看）

    private func artworkSection(_ item: PeachLibraryItem) -> some View {
        let stills = stillItems(for: item)
        return Group {
            if !stills.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("剧照")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(stills) { still in
                                let zoomID = "peach-still-\(item.id)-\(still.id)"
                                Button {
                                    viewingStill = StillViewerItem(localPath: still.localPath, remoteURL: still.remoteURL, sourceID: zoomID)
                                } label: {
                                    PeachAdaptiveStillThumbnail(localPath: still.localPath, remoteURL: still.remoteURL)
                                        .frame(width: 148, height: 96)
                                        .momZoomSource(id: zoomID, in: zoomNamespace, cornerRadius: 10)
                                }
                                .buttonStyle(.momRowPress)
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                }
            }
        }
    }

    // MARK: 演员头像横滑（5.1 collection / performer 区）

    private func collectionSection(_ item: PeachLibraryItem) -> some View {
        Group {
            if !item.metadata.actorNames.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("演员")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(item.metadata.actorNames, id: \.self) { name in
                                NavigationLink {
                                    PeachActressDetailView(name: name)
                                        .momZoomDestination(id: "peach-actor-\(name)", in: zoomNamespace)
                                } label: {
                                    VStack(spacing: 6) {
                                        PeachActorAvatar(urlString: item.metadata.actorAvatarURLStrings[name] ?? "", name: name)
                                            .frame(width: 64, height: 64)
                                            .clipShape(Circle())
                                            .momZoomSource(
                                                id: "peach-actor-\(name)",
                                                in: zoomNamespace,
                                                cornerRadius: 32
                                            )
                                        Text(name)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                            .frame(width: 78)
                                    }
                                }
                                .buttonStyle(.momRowPress)
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                }
            }
        }
    }

    // MARK: 元数据卡

    private func metadataCard(_ item: PeachLibraryItem) -> some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: 8) {
                Text("元数据")
                    .font(.subheadline.weight(.semibold))
                detailRow("番号", displayCode(item))
                if !item.metadata.releaseDate.isEmpty { detailRow("发行日期", item.metadata.releaseDate) }
                if !item.metadata.studio.isEmpty { detailRow("片商", item.metadata.studio) }
                if !item.metadata.series.isEmpty { detailRow("系列", item.metadata.series) }
                if !item.metadata.director.isEmpty { detailRow("导演", item.metadata.director) }
                if item.metadata.duration > 0 { detailRow("时长", durationText(item.metadata.duration)) }
                if !item.metadata.rating.isEmpty { detailRow("评分", item.metadata.rating) }
                if !item.metadata.genreList.isEmpty { detailRow("类型", item.metadata.genreList.joined(separator: " / ")) }
                if !item.metadata.originalTitle.isEmpty { detailRow("原始标题", item.metadata.originalTitle) }
                if !item.metadata.sourceName.isEmpty { detailRow("刮削来源", item.metadata.sourceName) }
                if !item.metadata.country.isEmpty { detailRow("地区", item.metadata.country) }
            }
        }
        .padding(.horizontal, 18)
    }

    private func sourceCard(_ item: PeachLibraryItem) -> some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            VStack(alignment: .leading, spacing: 8) {
                Text("文件与刮削状态")
                    .font(.subheadline.weight(.semibold))
                detailRow("文件来源", item.record.source.title)
                detailRow("文件大小", ByteCountFormatter.string(fromByteCount: Int64(item.record.bytes), countStyle: .file))
                detailRow("文件路径", item.record.path)
                detailRow("封面", coverSourceDescription(item))
                if !item.coverPath.isEmpty { detailRow("手动封面", item.coverPath) }
                detailRow("状态", item.status.title)
                if !item.lastError.isEmpty {
                    Text(item.lastError)
                        .font(.caption)
                        .foregroundStyle(StateColor.errorText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if pipeline.progress.running {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(pipeline.progress.message)
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(2)
                    }
                }
            }
        }
        .padding(.horizontal, 18)
    }

    private func recognitionBlock(_ item: PeachLibraryItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Task {
                    do {
                        let recognized = try await PeachRecognitionService.shared.recognize(record: item.record)
                        await MainActor.run {
                            recognitionMessage = recognized.code.isEmpty ? "未识别到番号" : "识别番号：\(recognized.code)（\(recognized.ocrText)）"
                        }
                    } catch {
                        await MainActor.run { recognitionMessage = "识图失败：\(error.localizedDescription)" }
                    }
                }
            } label: {
                Label("截帧识图", systemImage: "viewfinder")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .modifier(PeachGlassPillModifier())
            }
            .buttonStyle(.momRowPress)
            if !recognitionMessage.isEmpty {
                Text(recognitionMessage).font(.footnote).foregroundStyle(TextColor.secondary)
            }
        }
        .padding(.horizontal, 18)
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: Space.xs) {
            Text(title)
                .font(.caption)
                .foregroundStyle(TextColor.secondary)
                .frame(width: 68, alignment: .leading)
            Text(value.isEmpty ? "—" : value)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// 播放可用性只取决于「有没有可解析的 115 身份」；扫描/刮削任务运行中不再禁用播放按钮。
    private func playDisabled(_ item: PeachLibraryItem) -> Bool {
        if item.record.isSTRMIndexOnly { return true }
        guard item.record.source == .cloud115 else { return false }
        return item.record.remotePickCode.isEmpty
            && item.record.remoteIdentifier.isEmpty
            && item.record.directoryIdentifier.isEmpty
    }

    private func displayCode(_ item: PeachLibraryItem) -> String {
        if !item.metadata.normalizedNumber.isEmpty { return item.metadata.normalizedNumber }
        return PeachFilenameCodeRules.code(fromFileName: item.record.name)
    }

    private func durationText(_ seconds: Double) -> String {
        let total = Int((seconds / 60.0).rounded())
        if total >= 60 { return "\(total / 60) 小时 \(total % 60) 分钟" }
        return "\(total) 分钟"
    }

    private func prefilledQuery(_ item: PeachLibraryItem) -> String {
        let code = displayCode(item)
        if !code.isEmpty { return code }
        return item.metadata.title.isEmpty ? (item.record.name as NSString).deletingPathExtension : item.metadata.title
    }

    private func coverSourceDescription(_ item: PeachLibraryItem) -> String {
        if !item.effectivePosterPath.isEmpty { return item.effectivePosterPath }
        let remote = item.effectiveRemotePosterURLString
        if Peach115OnlineArtifactSource.is115OnlineURL(remote) { return "115 在线预览（不下载到本地）" }
        if !remote.isEmpty { return remote }
        return "未生成"
    }

    /// 剧照来源：本地已落盘剧照优先；无本地剧照时直接使用 metadata.artworkURLStrings 里的 mom115:// 在线地址，
    /// 由 Peach115OnlineArtifactLoader 按需取链预览，不下载到本地。
    private func stillItems(for item: PeachLibraryItem) -> [PeachStillItem] {
        var result: [PeachStillItem] = []
        let code = item.metadata.normalizedNumber.isEmpty ? PeachFilenameCodeRules.code(fromFileName: item.record.name) : item.metadata.normalizedNumber
        let safe = PeachScrapeArtifacts.shared.safeCode(code)
        if !safe.isEmpty {
            let directory = PeachScrapeArtifacts.shared.artifactsDirectory(forCode: safe)
            if let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
                let local = names.filter { $0.lowercased().hasSuffix(".jpg") && $0.lowercased().hasPrefix(safe.lowercased() + "-") }
                    .sorted()
                    .map { directory.appendingPathComponent($0).path }
                for (index, path) in local.enumerated() {
                    result.append(PeachStillItem(id: index, localPath: path, remoteURL: ""))
                }
            }
        }
        if result.isEmpty {
            var seen = Set<String>()
            let online = item.metadata.artworkURLStrings.filter { Peach115OnlineArtifactSource.is115OnlineURL($0) && seen.insert($0).inserted }
            for (index, url) in online.enumerated() {
                result.append(PeachStillItem(id: 10000 + index, localPath: "", remoteURL: url))
            }
        }
        return result
    }
}

/// 媒体库详情页全屏高斯模糊封面背景（替换动态彩色背景）
private struct PeachCoverBlurBackdrop: View {
    let localPath: String
    let remoteURL: String
    @Environment(\.colorScheme) private var scheme
    @AppStorage("mom.privacyMode") private var privacyMode = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                (scheme == .dark ? Color.black : Color(white: 0.96))
                if !privacyMode {
                    PeachFillImage(localPath: localPath, remoteURL: remoteURL, cornerRadius: 0)
                        .frame(width: geo.size.width * 1.24, height: geo.size.height * 1.24)
                        .blur(radius: 46, opaque: true)
                        .opacity(scheme == .dark ? 0.58 : 0.42)
                        .scaleEffect(1.06)
                }
                (scheme == .dark ? Color.black.opacity(0.42) : Color.white.opacity(0.52))
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }
}

private struct PeachStillItem: Identifiable {
    let id: Int
    let localPath: String
    let remoteURL: String
}

/// 剧照自适应圆角：圆角随卡片尺寸连续计算（continuous 曲线），不是固定写死半径。
private struct PeachAdaptiveStillThumbnail: View {
    let localPath: String
    let remoteURL: String
    @AppStorage("mom.privacyMode") private var privacyMode = false

    var body: some View {
        GeometryReader { geo in
            let minSide = min(geo.size.width, geo.size.height)
            let radius = max(10, min(22, minSide * 0.16))
            PeachFillImage(localPath: localPath, remoteURL: remoteURL, cornerRadius: radius)
                .frame(width: geo.size.width, height: geo.size.height)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
                .overlay {
                    if privacyMode {
                        PrivacyLockOverlay(minSize: 20, maxSize: 32)
                    }
                }
                .shadow(color: Color.black.opacity(0.16), radius: 6, y: 3)
        }
    }
}

private struct StillViewerItem: Identifiable {
    let id = UUID()
    let localPath: String
    let remoteURL: String
    let sourceID: String
}

private struct PeachStillViewer: View {
    let still: StillViewerItem
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .ignoresSafeArea()
                    .blur(radius: privacyMode ? 24 : 0)
                    .animation(Motion.control, value: privacyMode)
            } else {
                ProgressView().tint(.white)
            }
            if privacyMode {
                PrivacyLockOverlay(minSize: 44, maxSize: 56)
            }
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.momRowPress)
                    .accessibilityLabel("关闭剧照")
                }
                .padding(.horizontal, 16)
                Spacer()
            }
        }
        .preferredColorScheme(.dark)
        .task(id: still.id) { await loadImage() }
    }

    private func loadImage() async {
        if !still.localPath.isEmpty, let local = UIImage(contentsOfFile: still.localPath) {
            await MainActor.run { image = local }
            return
        }
        if Peach115OnlineArtifactSource.is115OnlineURL(still.remoteURL),
           let online = await Peach115OnlineArtifactLoader.shared.image(for: still.remoteURL) {
            await MainActor.run { image = online }
        }
    }
}

private struct PeachActorAvatar: View {
    let urlString: String
    let name: String
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.08))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: privacyMode ? 18 : 0)
                    .animation(Motion.control, value: privacyMode)
            } else {
                Text(String(name.prefix(1)))
                    .font(.title3.weight(.bold))
                    .foregroundStyle(TextColor.secondary)
            }
            if privacyMode, image != nil {
                PrivacyLockOverlay(minSize: 18, maxSize: 26)
            }
        }
        .task(id: urlString) {
            guard let url = URL(string: urlString), !urlString.isEmpty else { return }
            var request = URLRequest(url: url)
            request.timeoutInterval = 12
            if let data = try? await URLSession.shared.data(for: request).0, let loaded = UIImage(data: data) {
                await MainActor.run { image = loaded }
            }
        }
    }
}

// MARK: - 5.1 手动裁切封面（3:4 取景，保存 Documents/Covers/<id>.jpg 并绑定媒体库）

struct PeachCoverCropView: View {
    let item: PeachLibraryItem
    @Environment(\.dismiss) private var dismiss
    @StateObject private var library = PeachLibraryStore.shared
    @State private var image: UIImage?
    @State private var loading = true
    @State private var errorText = ""
    @State private var saving = false
    @State private var showPhotoPicker = false
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var viewportSize: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                GeometryReader { geo in
                    let maxW = max(120, geo.size.width - 32)
                    let maxH = max(160, geo.size.height - 16)
                    let viewportW = min(maxW, maxH * 0.75)
                    let viewportH = viewportW * 4.0 / 3.0
                    ZStack {
                        if loading {
                            ProgressView().tint(.white)
                            Text("正在加载封面…").font(.caption).foregroundStyle(.white.opacity(0.7)).offset(y: 28)
                        } else if let image {
                            cropCanvas(image: image, viewport: CGSize(width: viewportW, height: viewportH))
                        } else {
                            VStack(spacing: 10) {
                                Image(systemName: "photo").font(.largeTitle).foregroundStyle(.white.opacity(0.6))
                                Text(errorText.isEmpty ? "暂无封面图，可从图库选择一张" : errorText)
                                    .font(.footnote)
                                    .foregroundStyle(.white.opacity(0.75))
                                    .multilineTextAlignment(.center)
                                Button("从图库选择一张") { showPhotoPicker = true }
                                    .buttonStyle(.momRowPress)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 16).padding(.vertical, 10)
                                    .modifier(PeachGlassPillModifier())
                            }
                            .padding(.horizontal, 24)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .onAppear {
                        if viewportSize != CGSize(width: viewportW, height: viewportH) {
                            viewportSize = CGSize(width: viewportW, height: viewportH)
                        }
                    }
                    .onChange(of: geo.size) { _ in
                        viewportSize = CGSize(width: viewportW, height: viewportH)
                    }
                }
                bottomBar
            }
        }
        .preferredColorScheme(.dark)
        .task { await loadImage() }
        .sheet(isPresented: $showPhotoPicker) {
            PeachPhotoPicker { picked in
                showPhotoPicker = false
                guard let picked else { return }
                image = PeachCoverCropRules.normalizedImage(picked)
                resetTransform()
                loading = false
                errorText = ""
            }
        }
    }

    private var header: some View {
        HStack {
            Button("取消") { dismiss() }
                .font(.body.weight(.medium))
                .foregroundStyle(.white)
                .frame(minWidth: 44, minHeight: 44)
            Spacer()
            Text("裁切封面")
                .font(.headline.weight(.semibold))
                .foregroundStyle(.white)
            Spacer()
            Button(saving ? "保存中…" : "保存") { save() }
                .font(.body.weight(.semibold))
                .foregroundStyle(image == nil || saving ? Color.white.opacity(0.4) : Color(hex: 0xF5B33F))
                .frame(minWidth: 56, minHeight: 44)
                .disabled(image == nil || saving)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            Text("拖动调整位置 · 双指缩放 · 固定 3:4 取景")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.65))
            HStack(spacing: 10) {
                Button("从图库选择一张") { showPhotoPicker = true }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .modifier(PeachGlassPillModifier())
                    .buttonStyle(.momRowPress)
                if hasManualCover {
                    Button("恢复原封面") { restoreOriginal() }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .modifier(PeachGlassPillModifier())
                        .buttonStyle(.momRowPress)
                }
            }
            .padding(.bottom, 12)
        }
    }

    private var hasManualCover: Bool {
        !item.coverPath.isEmpty && FileManager.default.fileExists(atPath: item.coverPath)
    }

    private func cropCanvas(image: UIImage, viewport: CGSize) -> some View {
        let cgW = CGFloat(image.cgImage?.width ?? Int(image.size.width))
        let cgH = CGFloat(image.cgImage?.height ?? Int(image.size.height))
        let fitScale = max(viewport.width / max(1, cgW), viewport.height / max(1, cgH))
        let scale = fitScale * zoom
        let displayW = cgW * scale
        let displayH = cgH * scale
        let maxZoom = max(1, min(8, 1 + 1.0 / max(0.0001, fitScale)))
        return ZStack {
            Image(uiImage: image)
                .resizable()
                .frame(width: displayW, height: displayH)
                .offset(offset)
            Rectangle()
                .stroke(Color.white.opacity(0.92), lineWidth: 1.5)
                .frame(width: viewport.width, height: viewport.height)
                .allowsHitTesting(false)
            // 3:4 取景框外压暗
            Color.black.opacity(0.45)
                .mask(
                    Rectangle().fill(Color.white)
                        .overlay(Rectangle().frame(width: viewport.width, height: viewport.height).blendMode(.destinationOut))
                        .compositingGroup()
                )
                .allowsHitTesting(false)
        }
        .frame(width: viewport.width, height: viewport.height)
        .clipped()
        .contentShape(Rectangle())
        .gesture(
            DragGesture()
                .onChanged { value in
                    offset = clampedOffset(CGSize(width: baseOffset.width + value.translation.width,
                                                  height: baseOffset.height + value.translation.height),
                                           display: CGSize(width: displayW, height: displayH), viewport: viewport)
                }
                .onEnded { _ in baseOffset = offset }
        )
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { value in
                    let proposed = min(maxZoom, max(1, baseZoom * value))
                    zoom = proposed
                    let nextScale = fitScale * proposed
                    offset = clampedOffset(offset, display: CGSize(width: cgW * nextScale, height: cgH * nextScale), viewport: viewport)
                }
                .onEnded { _ in
                    baseZoom = zoom
                    baseOffset = offset
                }
        )
    }

    private func clampedOffset(_ value: CGSize, display: CGSize, viewport: CGSize) -> CGSize {
        let maxX = max(0, (display.width - viewport.width) / 2)
        let maxY = max(0, (display.height - viewport.height) / 2)
        return CGSize(width: min(maxX, max(-maxX, value.width)), height: min(maxY, max(-maxY, value.height)))
    }

    private func resetTransform() {
        zoom = 1; baseZoom = 1; offset = .zero; baseOffset = .zero
    }

    private func loadImage() async {
        loading = true
        errorText = ""
        let loaded: UIImage? = await Task.detached(priority: .userInitiated) {
            // 优先级与 5.1 一致：手动覆盖封面 > 本地刮削封面 > 本地 posterURL > 网络封面。
            if !item.coverPath.isEmpty, let local = UIImage(contentsOfFile: item.coverPath) {
                return PeachCoverCropRules.normalizedImage(local)
            }
            if !item.localPosterPath.isEmpty, let local = UIImage(contentsOfFile: item.localPosterPath) {
                return PeachCoverCropRules.normalizedImage(local)
            }
            if let url = URL(string: item.metadata.localPosterURLString), url.isFileURL,
               let local = UIImage(contentsOfFile: url.path) {
                return PeachCoverCropRules.normalizedImage(local)
            }
            let remoteString = item.effectiveRemotePosterURLString
            if Peach115OnlineArtifactSource.is115OnlineURL(remoteString) {
                guard let online = await Peach115OnlineArtifactLoader.shared.image(for: remoteString) else { return nil }
                return PeachCoverCropRules.normalizedImage(online)
            }
            guard let url = URL(string: remoteString), !remoteString.isEmpty else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.setValue("https://javranking.cc/", forHTTPHeaderField: "Referer")
            guard let data = try? await URLSession.shared.data(for: request).0 else { return nil }
            return PeachCoverCropRules.image(from: data)
        }.value
        await MainActor.run {
            image = loaded
            loading = false
            if loaded == nil { errorText = "封面加载失败，可从图库选择一张" }
            resetTransform()
        }
    }

    private func save() {
        guard let image, !saving else { return }
        saving = true
        saveOnMain(image: image)
    }

    @MainActor
    private func saveOnMain(image: UIImage) {
        // 取景视口必须与 cropCanvas 实际 GeometryReader 计算一致；视口尺寸在布局时已记录。
        let viewportW: CGFloat
        let viewportH: CGFloat
        if viewportSize.width > 1, viewportSize.height > 1 {
            viewportW = viewportSize.width
            viewportH = viewportSize.height
        } else {
            let maxW = max(120, UIScreen.main.bounds.width - 32)
            let maxH = max(160, UIScreen.main.bounds.height - 230)
            viewportW = min(maxW, maxH * 0.75)
            viewportH = viewportW * 4.0 / 3.0
        }
        let cgW = CGFloat(image.cgImage?.width ?? Int(image.size.width))
        let cgH = CGFloat(image.cgImage?.height ?? Int(image.size.height))
        let fitScale = max(viewportW / max(1, cgW), viewportH / max(1, cgH))
        let scale = fitScale * zoom
        let displayW = cgW * scale
        let displayH = cgH * scale
        let originX = ((displayW - viewportW) / 2 - offset.width) / scale
        let originY = ((displayH - viewportH) / 2 - offset.height) / scale
        var pixelRect = CGRect(x: originX, y: originY, width: viewportW / scale, height: viewportH / scale)
        pixelRect = pixelRect.intersection(CGRect(x: 0, y: 0, width: cgW, height: cgH))
        guard pixelRect.width >= 4, pixelRect.height >= 4 else {
            saving = false
            errorText = "取景区域无效"
            return
        }
        let outScale = min(1, PeachCoverCropRules.manualCropMaxHeight / pixelRect.height)
        let outputSize = CGSize(width: max(1, floor(pixelRect.width * outScale)), height: max(1, floor(pixelRect.height * outScale)))
        let identifier = item.record.id
        let sourceImage = image
        let targetItem = item
        Task.detached(priority: .userInitiated) {
            guard let cropped = PeachCoverCropRules.cropped(sourceImage, to: pixelRect, outputSize: outputSize),
                  let path = PeachCoverCropRules.saveCoverImage(cropped, identifier: identifier) else {
                await MainActor.run { self.saving = false; self.errorText = "封面裁切或保存失败" }
                return
            }
            await MainActor.run {
                _ = self.library.setCoverPath(path, recordID: targetItem.id, originalPosterURL: targetItem.metadata.posterURLString)
                self.saving = false
                self.dismiss()
            }
        }
    }

    private func restoreOriginal() {
        _ = library.restoreOriginalCover(recordID: item.id)
        dismiss()
    }
}

private struct PeachPhotoPicker: UIViewControllerRepresentable {
    let onPicked: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 1
        let controller = PHPickerViewController(configuration: config)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPicked: (UIImage?) -> Void
        init(onPicked: @escaping (UIImage?) -> Void) { self.onPicked = onPicked }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
                onPicked(nil)
                return
            }
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                DispatchQueue.main.async { self.onPicked(object as? UIImage) }
            }
        }
    }
}

// MARK: - 5.1 手动搜索页（PeachManualScrapeViewController）

struct PeachManualScrapeView: View {
    let record: PeachMediaRecord
    let prefilledQuery: String
    var onFinished: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @StateObject private var pipeline = PeachPipelineService.shared

    @State private var query: String = ""
    @State private var results: [PeachMediaMetadata] = []
    @State private var searching = false
    @State private var saving = false
    @State private var hasSearched = false
    @State private var statusText = ""
    @State private var selectedResult: PeachMediaMetadata?
    @State private var showConfirm = false
    @State private var showResultAlert = false
    @State private var resultAlertTitle = ""
    @State private var resultAlertMessage = ""
    @State private var resultAlertSuccess = false
    @State private var generation = 0
    @State private var searchTask: Task<Void, Never>?
    @State private var didAutoSearch = false

    init(record: PeachMediaRecord, prefilledQuery: String = "", onFinished: (() -> Void)? = nil) {
        self.record = record
        self.prefilledQuery = prefilledQuery
        self.onFinished = onFinished
        let trimmed = prefilledQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback: String = {
            let code = PeachFilenameCodeRules.code(fromFileName: record.name)
            if !code.isEmpty { return code }
            return (record.name as NSString).deletingPathExtension
        }()
        _query = State(initialValue: trimmed.isEmpty ? fallback : trimmed)
    }

    var body: some View {
        ZStack {
            DynamicBackground().ignoresSafeArea()
            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.md) {
                        searchCard
                        Text("原始文件：\(record.name)\n搜索结果仅来自当前启用的真实刮削源。")
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if saving {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在保存封面、写入 NFO 并更新媒体库…")
                                    .font(.subheadline.weight(.medium))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(Space.sm)
                            .modifier(PeachGlassPillModifier())
                        }
                        contentList
                    }
                    .padding(Space.margin)
                }
            }
        }
        .onAppear {
            if !didAutoSearch, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !prefilledQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                didAutoSearch = true
                runSearch()
            }
        }
        .onDisappear {
            searchTask?.cancel()
            searchTask = nil
            generation += 1
            searching = false
        }
        .alert("使用这条结果重新刮削？", isPresented: $showConfirm) {
            Button("取消", role: .cancel) { selectedResult = nil }
            Button("确认重新刮削") {
                if let metadata = selectedResult { confirmRescrape(metadata) }
            }
        } message: {
            if let metadata = selectedResult {
                Text("\(metadata.title)\n来源：\(metadata.sourceName.isEmpty ? "未知" : metadata.sourceName)\n确认后将保存封面、写入 NFO 并更新媒体库。")
            }
        }
        .alert(resultAlertTitle, isPresented: $showResultAlert) {
            Button("好的") {
                if resultAlertSuccess {
                    onFinished?()
                    dismiss()
                }
            }
        } message: {
            Text(resultAlertMessage)
        }
    }

    private var header: some View {
        HStack {
            Button("取消") { cancelAndDismiss() }
                .font(.body.weight(.medium))
                .frame(minWidth: 44, minHeight: 44)
            Spacer()
            Text("手动搜索")
                .font(.headline.weight(.semibold))
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private var searchCard: some View {
        GlassCard(radius: Radius.card, padding: Space.sm) {
            HStack(spacing: Space.xs) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline)
                        .foregroundStyle(TextColor.secondary)
                    TextField("输入番号或名称", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit { runSearch() }
                        .disabled(searching || saving)
                    if !query.isEmpty && !searching && !saving {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(TextColor.secondary)
                        }
                        .buttonStyle(.momRowPress)
                        .accessibilityLabel("清除搜索词")
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 42)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))

                Button {
                    runSearch()
                } label: {
                    Text(searching ? "搜索中…" : "搜索")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Brand.onAccentControl)
                        .padding(.horizontal, 14)
                        .frame(height: 42)
                        .background(Capsule().fill(Brand.accentControl))
                }
                .buttonStyle(.momRowPress)
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searching || saving || pipeline.progress.running)
                .opacity(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searching || saving || pipeline.progress.running ? 0.45 : 1)
            }
        }
    }

    @ViewBuilder
    private var contentList: some View {
        if searching {
            GlassCard(radius: Radius.card, padding: Space.lg) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在搜索…").font(.subheadline).foregroundStyle(TextColor.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        } else if !hasSearched {
            GlassCard(radius: Radius.card, padding: Space.lg) {
                VStack(spacing: 6) {
                    Text("输入番号或名称后搜索")
                        .font(.subheadline.weight(.medium))
                    Text("有结果时会显示封面、名称和来源")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        } else if results.isEmpty {
            GlassCard(radius: Radius.card, padding: Space.lg) {
                Text(statusText.isEmpty ? "刮削源没有匹配结果" : statusText)
                    .font(.subheadline)
                    .foregroundStyle(TextColor.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            LazyVStack(spacing: Space.sm) {
                ForEach(results, id: \.stableSearchID) { metadata in
                    Button {
                        guard !searching && !saving else { return }
                        selectedResult = metadata
                        showConfirm = true
                    } label: {
                        resultRow(metadata)
                    }
                    .buttonStyle(.momRowPress)
                    .disabled(searching || saving)
                }
            }
        }
    }

    private func resultRow(_ metadata: PeachMediaMetadata) -> some View {
        GlassCard(radius: Radius.card, padding: Space.sm) {
            HStack(alignment: .top, spacing: Space.sm) {
                PeachPosterImage(
                    localPath: "",
                    remoteURL: metadata.posterURLString,
                    cornerRadius: 16,
                    autoCrop: false
                )
                .frame(width: 64, height: 88)
                .clipped()
                VStack(alignment: .leading, spacing: 4) {
                    Text(metadata.effectiveTitle.isEmpty ? "未命名结果" : metadata.effectiveTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    Text(resultSubtitle(metadata))
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 96, alignment: .top)
        }
    }

    private func resultSubtitle(_ metadata: PeachMediaMetadata) -> String {
        var parts: [String] = []
        if !metadata.normalizedNumber.isEmpty { parts.append(metadata.normalizedNumber) }
        parts.append("来源：\(metadata.sourceName.isEmpty ? "未知" : metadata.sourceName)")
        if !metadata.releaseDate.isEmpty { parts.append(metadata.releaseDate) }
        return parts.joined(separator: " · ")
    }

    private func cancelAndDismiss() {
        searchTask?.cancel()
        searchTask = nil
        generation += 1
        searching = false
        dismiss()
    }

    private func runSearch() {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty, !searching, !saving else { return }
        searchTask?.cancel()
        generation += 1
        let current = generation
        searching = true
        hasSearched = true
        results = []
        statusText = "正在搜索…"
        searchTask = Task { @MainActor in
            do {
                let found = try await pipeline.searchMetadata(query: keyword, record: record)
                guard current == generation, !Task.isCancelled else { return }
                results = found
                searching = false
                statusText = found.isEmpty ? "刮削源没有匹配结果" : "找到 \(found.count) 条真实刮削源结果"
            } catch let failure as PeachScrapeFailure where failure.isCancellation {
                guard current == generation else { return }
                searching = false
            } catch is CancellationError {
                guard current == generation else { return }
                searching = false
            } catch {
                guard current == generation else { return }
                results = []
                searching = false
                let message = error.localizedDescription
                statusText = message.isEmpty ? "刮削源没有匹配结果" : message
            }
        }
    }

    private func confirmRescrape(_ metadata: PeachMediaMetadata) {
        guard !saving else { return }
        selectedResult = nil
        saving = true
        Task { @MainActor in
            do {
                _ = try await pipeline.rescrape(record: record, using: metadata)
                saving = false
                resultAlertTitle = "重新刮削完成"
                resultAlertMessage = "已保存封面、写入 NFO 并更新媒体库。"
                resultAlertSuccess = true
                showResultAlert = true
            } catch {
                saving = false
                resultAlertTitle = "重新刮削失败"
                resultAlertMessage = error.localizedDescription
                resultAlertSuccess = false
                showResultAlert = true
            }
        }
    }
}

private extension PeachMediaMetadata {
    var stableSearchID: String {
        "\(sourceName)|\(normalizedNumber)|\(title)|\(posterURLString)"
    }
}

// MARK: - 5.1 未刮削页（PeachUnscrapedViewController）

public struct PeachUnscrapedListView: View {
    public init() {}

    @StateObject private var library = PeachLibraryStore.shared
    @StateObject private var pipeline = PeachPipelineService.shared
    @State private var manualRecord: PeachMediaRecord?

    private var items: [PeachLibraryItem] {
        library.unscrapedItems.sorted { $0.record.createdAt > $1.record.createdAt }
    }

    public var body: some View {
        List {
            if items.isEmpty {
                Section {
                    Text("暂无未刮削条目")
                        .font(.subheadline)
                        .foregroundStyle(TextColor.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, Space.xl)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    ForEach(items) { item in
                        Button {
                            manualRecord = item.record
                        } label: {
                            unscrapedRow(item)
                        }
                        .buttonStyle(.momRowPress)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: Space.margin, bottom: 4, trailing: Space.margin))
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                pipeline.retry(record: item.record)
                            } label: {
                                Label("重试", systemImage: "arrow.clockwise")
                            }
                            .tint(Brand.accentText)
                            .disabled(pipeline.progress.running)
                            Button {
                                manualRecord = item.record
                            } label: {
                                Label("手动搜索", systemImage: "magnifyingglass")
                            }
                            .tint(.gray)
                        }
                    }
                } header: {
                    HStack {
                        Text("待处理 \(items.count) 条")
                        Spacer()
                        if pipeline.progress.running {
                            Text("已完成 \(pipeline.progress.completed)/\(pipeline.progress.total)")
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(TextColor.secondary)
                    .textCase(nil)
                }
            }
            if pipeline.progress.running {
                Section {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(pipeline.progress.message)
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(2)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackgroundCompatHidden()
        .background {
            DynamicBackground().ignoresSafeArea()
        }
        .navigationTitle("未刮削")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    pipeline.rescrapeUnscraped()
                } label: {
                    Label("一键重新刮削", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .disabled(items.isEmpty || pipeline.progress.running)
                .accessibilityLabel("一键重新刮削全部未刮削条目")
            }
        }
        .sheet(item: $manualRecord) { record in
            PeachManualScrapeView(record: record, prefilledQuery: defaultQuery(record))
        }
    }

    private func unscrapedRow(_ item: PeachLibraryItem) -> some View {
        GlassCard(radius: Radius.row, padding: Space.md) {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.metadata.title.isEmpty ? (item.record.name.isEmpty ? "未命名资源" : item.record.name) : item.metadata.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(subtitle(item))
                    .font(.caption)
                    .foregroundStyle(item.lastError.isEmpty ? TextColor.secondary : Color.red.opacity(0.9))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func subtitle(_ item: PeachLibraryItem) -> String {
        let source: String
        switch item.record.source {
        case .cloud115: source = "115 网盘"
        case .local: source = "本地媒体"
        }
        let tail = item.lastError.isEmpty ? "尚未完成刮削" : item.lastError
        return "\(source) · \(tail)"
    }

    private func defaultQuery(_ record: PeachMediaRecord) -> String {
        let code = PeachFilenameCodeRules.code(fromFileName: record.name)
        if !code.isEmpty { return code }
        return (record.name as NSString).deletingPathExtension
    }
}

private extension View {
    @ViewBuilder
    func scrollContentBackgroundCompatHidden() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(.hidden)
        } else {
            self
        }
    }
}
