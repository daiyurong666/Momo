import SwiftUI
import UIKit
import MOMDesign
import MOMPlayer

@MainActor
private final class HubPostViewModel: ObservableObject {
    let subscription: ImportedSubscription
    let item: HubItem
    let referer: String
    @Published var detail: HubPostDetail?
    @Published var loading = false
    @Published var errorText: String?
    @Published var siteAccessMessage: String?
    private var runtime: HubRuntime?

    init(subscription: ImportedSubscription, item: HubItem, referer: String) {
        self.subscription = subscription
        self.item = item
        self.referer = referer
    }

    func load() async {
        guard !loading else { return }
        loading = true
        errorText = nil
        defer { loading = false }
        do {
            let package = try HubStore.shared.decodedPackage(id: subscription.id)
            let runtime = try HubRuntimeManager.shared.runtime(for: package)
            self.runtime = runtime
            let result = try await runtime.call("post", input: ["id": item.id])
            let parsed = HubValueParser.post(result, fallback: item)
            guard parsed.id == item.id || !parsed.content.isEmpty || !parsed.images.isEmpty || !parsed.title.isEmpty else {
                throw SubscriptionError.invalidResponse
            }
            detail = parsed
            HubSiteAccessCenter.shared.clear(sourceID: subscription.id)
        } catch {
            let parsed = HubSiteAccessSignal.parse(error)
            errorText = parsed.message
            if parsed.needsSiteAccess || HubSiteAccessCenter.shared.issue(for: subscription.id) != nil {
                siteAccessMessage = parsed.message
            }
        }
    }
}

public struct HubPostDetailView: View {
    public let subscription: ImportedSubscription
    public let item: HubItem
    public let referer: String

    @StateObject private var model: HubPostViewModel
    @StateObject private var favorites = HubFavoritesStore.shared
    @StateObject private var siteCenter = HubSiteAccessCenter.shared
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var showSiteAccess = false
    @State private var postVideo: HubPostVideoSelection?
    @Namespace private var zoomNamespace

    public init(subscription: ImportedSubscription, item: HubItem, referer: String) {
        self.subscription = subscription
        self.item = item
        self.referer = referer
        _model = StateObject(wrappedValue: HubPostViewModel(subscription: subscription, item: item, referer: referer))
    }

    private var isLiked: Bool {
        favorites.isFavorite(subscriptionID: subscription.id, itemID: item.favoriteKey)
    }

    public var body: some View {
        ZStack {
            HubBlurredCoverBackground(urlString: model.detail?.cover ?? item.cover, referer: referer)

            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    headerCard
                    if let error = model.errorText {
                        errorCard(error)
                    }
                    if model.loading && model.detail == nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在加载图文…")
                                .font(.subheadline)
                                .foregroundStyle(TextColor.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Space.lg)
                    }
                    if let detail = model.detail {
                        if !detail.plainContent.isEmpty {
                            sectionCard {
                                Text(detail.plainContent)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineSpacing(5)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        mediaSection(detail)
                        if !detail.related.isEmpty {
                            relatedSection(detail.related)
                        }
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.sm)
                .padding(.bottom, Space.xxl)
            }
        }
        .navigationTitle("图文详情")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showSiteAccess = true
                } label: {
                    Image(systemName: "shield.lefthalf.filled")
                        .foregroundStyle(.primary)
                }
                .accessibilityLabel("站点验证与 Cookie")
            }
        }
        .task { await model.load() }
        .sheet(isPresented: $showSiteAccess) {
            HubSiteAccessPanel(subscription: subscription) {
                Task { await model.load() }
            }
        }
        .fullScreenCover(item: $postVideo) { selection in
            HubPostVideoPlayer(title: model.detail?.title ?? item.title, urlString: selection.url, poster: selection.poster, referer: referer, subscriptionID: subscription.id)
        }
    }

    // MARK: 顶部

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let cover = model.detail?.cover ?? (item.cover.isEmpty ? nil : item.cover), !cover.isEmpty {
                HubRemoteImage(urlString: cover, referer: referer, aspectRatio: 16.0 / 9.0)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(Color.white.opacity(0.16), lineWidth: 0.6))
                    .shadow(color: Color.black.opacity(0.24), radius: 18, y: 8)
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.detail?.title ?? item.title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    let detail = model.detail
                    let meta = [detail?.author ?? item.author, detail?.createdAt ?? item.subtitle, detail?.stats ?? ""]
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    withAnimation(Motion.favorite) {
                        _ = favorites.toggle(subscriptionID: subscription.id, itemID: item.favoriteKey)
                    }
                } label: {
                    Image(systemName: isLiked ? "heart.fill" : "heart")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(isLiked ? Color.red : Color.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(HubPressStyle())
                .modifier(HubGlassCapsule())
                .accessibilityLabel(isLiked ? "取消喜欢" : "喜欢")
            }
            let tags = model.detail?.tags ?? item.tags
            if !tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tags, id: \.self) { tag in
                            Text(tag)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(TextColor.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.07), in: Capsule())
                        }
                    }
                }
            }
        }
    }

    // MARK: 媒体

    private func mediaSection(_ detail: HubPostDetail) -> some View {
        let images = detail.media.filter { $0.kind == "video" }.isEmpty ? detail.images : detail.media.filter { $0.kind == "image" }.map(\.url)
        let videos = detail.media.filter { $0.kind == "video" }
        return VStack(alignment: .leading, spacing: Space.sm) {
            ForEach(videos) { media in
                Button {
                    postVideo = HubPostVideoSelection(url: media.url, poster: media.poster)
                } label: {
                    ZStack {
                        if !media.poster.isEmpty {
                            HubRemoteImage(urlString: media.poster, referer: referer, aspectRatio: 16.0 / 9.0)
                        } else {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        }
                        Image(systemName: "play.circle.fill")
                            .font(.largeTitle.weight(.semibold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                    }
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.momRowPress)
                .accessibilityLabel("播放帖子视频")
            }
            ForEach(Array(images.enumerated()), id: \.offset) { _, url in
                HubPostImage(urlString: url, referer: referer, privacyMode: privacyMode)
            }
        }
    }

    private func relatedSection(_ related: [HubItem]) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Text("相关推荐")
                .font(.headline)
                .foregroundStyle(.primary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Space.sm) {
                    ForEach(related.prefix(12)) { entry in
                        NavigationLink {
                            HubDetailView(subscription: subscription, item: entry, referer: referer)
                                .momZoomDestination(id: "hub-related-\(entry.uid)", in: zoomNamespace)
                        } label: {
                            HubItemCard(
                                item: entry,
                                referer: referer,
                                cornerRadius: 14,
                                coverWidth: 142,
                                zoomID: "hub-related-\(entry.uid)",
                                zoomNamespace: zoomNamespace
                            )
                            .frame(width: 142, alignment: .topLeading)
                        }
                        .buttonStyle(.momRowPress)
                    }
                }
            }
        }
    }

    private func errorCard(_ text: String) -> some View {
        GlassCard(radius: Radius.row, padding: Space.md) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(StateColor.warningText)
                    Text(text)
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    if model.siteAccessMessage != nil || siteCenter.issue(for: subscription.id) != nil {
                        Button {
                            showSiteAccess = true
                        } label: {
                            Label("站点验证与 Cookie", systemImage: "shield.lefthalf.filled")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    Button {
                        Task { await model.load() }
                    } label: {
                        Text("重试")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private func sectionCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        GlassCard(radius: Radius.card, padding: Space.md) {
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct HubPostVideoSelection: Identifiable {
    let id = UUID()
    let url: String
    let poster: String
}

// MARK: - 帖子图片

struct HubPostImage: View {
    let urlString: String
    let referer: String
    let privacyMode: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(0.06))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .blur(radius: privacyMode ? 26 : 0)
                    .animation(Motion.control, value: privacyMode)
                if privacyMode {
                    PrivacyLockOverlay(maxSize: 42)
                }
            } else if failed || urlString.isEmpty {
                Image(systemName: "photo")
                    .font(.title2.weight(.light))
                    .foregroundStyle(.tertiary)
                    .frame(height: 180)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(height: 180)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.5))
        .task(id: urlString) {
            if let cached = HubImageLoader.shared.cachedImage(for: urlString) {
                image = cached
                failed = false
                return
            }
            let loaded = await HubImageLoader.shared.loadImage(urlString: urlString, referer: referer)
            if reduceMotion {
                image = loaded
            } else {
                withAnimation(Motion.coverRatio) { image = loaded }
            }
            failed = loaded == nil
        }
    }
}

// MARK: - 帖子内嵌视频

struct HubPostVideoPlayer: View {
    let title: String
    let urlString: String
    let poster: String
    let referer: String
    let subscriptionID: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var playbackError: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let url = URL(string: urlString) {
                MOMPlayerView(
                    title: title,
                    episode: 1,
                    totalEpisodes: 1,
                    autoplay: true,
                    showsCloseButton: true,
                    closeSymbol: "chevron.left",
                    privacyMode: privacyMode,
                    load: { _ in
                        var headers: [String: String] = [:]
                        if let package = try? HubStore.shared.decodedPackage(id: subscriptionID) {
                            let scope = HubCookieScope(package: package)
                            if scope.isAuthorized(url) {
                                let cookie = HubCookieJar.shared.cookieHeader(sourceID: subscriptionID, url: url)
                                if !cookie.isEmpty { headers["Cookie"] = cookie }
                            }
                        }
                        return MOMPlayerPlan(
                            episode: 1,
                            totalEpisodes: 1,
                            title: title,
                            subtitle: "图文视频",
                            sources: [MOMPlayerSource(url: url, headers: headers, subtitleTitle: title, label: "直链", fastStart: true)]
                        )
                    },
                    onClose: { dismiss() }
                )
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.white)
                    Text("视频地址无效")
                        .foregroundStyle(.white)
                    Button("返回") { dismiss() }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(height: 38)
                        .background(.white.opacity(0.16), in: Capsule())
                }
            }
        }
        .statusBar(hidden: true)
    }
}