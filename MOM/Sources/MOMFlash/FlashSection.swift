import AVFoundation
import SwiftUI
import MOMDesign

// MARK: - 快闪（竖滑短视频流）
/// 一屏一条，上下滑动切换；只有居中那条在播放，滑走即释放播放器。
///
/// 视频按素材原始尺寸整屏居中，不避让悬浮底栏（TabBar 玻璃盖在视频上属预期）；
/// 进度条与控件抬到底栏之上。
/// 分页对齐靠两点：外圈几何读安全区（拿到底栏高度），内圈滚动忽略安全区铺满，
/// 细胞高度 = 安全区高 + 上下 inset，正好等于整屏。
public struct FlashSection: View {
    @StateObject private var store = FlashFeedStore()
    @State private var activeIndex = 0
    @State private var isMuted = true   // 默认静音，右上按钮切换
    @State private var feedToken = UUID()

    @Environment(\.verticalSizeClass) private var vSize

    private var isLandscape: Bool { vSize == .compact }

    public init() {}

    public var body: some View {
        GeometryReader { safe in
            let fullH = safe.size.height + safe.safeAreaInsets.top + safe.safeAreaInsets.bottom
            // 横屏会隐藏底栏，控件直接沉到屏幕底
            let bottomSafe = vSize == .compact ? 0 : safe.safeAreaInsets.bottom
            let topSafe = safe.safeAreaInsets.top

            ZStack {
                // 视频铺不满时露出的是动态背景，铺满整屏，不留黑边
                DynamicBackground().ignoresSafeArea()

                if store.items.isEmpty {
                    placeholder
                } else {
                    feed(
                        page: CGSize(width: safe.size.width, height: fullH),
                        bottomSafe: bottomSafe,
                        topSafe: topSafe
                    )

                    FlashChromeOverlay(
                        item: store.items.indices.contains(activeIndex) ? store.items[activeIndex] : nil,
                        isMuted: isMuted,
                        topSafe: topSafe,
                        isLandscape: isLandscape,
                        onRefresh: refreshByShuffle,
                        onToggleMute: { isMuted.toggle() }
                    )
                    .ignoresSafeArea(edges: .top)
                }

                if store.isLoading && !store.items.isEmpty {
                    ProgressView()
                        .tint(.primary)
                        .padding(Space.md)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, Space.lg)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .onPreferenceChange(CellCenterKey.self) { centers in
                updateActive(centers, mid: safe.frame(in: .global).midY)
            }
        }
        .modifier(FlashTabBar(hidden: isLandscape))
        .task { configureAudioSession() }
        .task { await autoRefreshLoop() }
        .onAppear { enterPage() }
        .onReceive(NotificationCenter.default.publisher(for: .flashToggleMute)) { _ in
            isMuted.toggle()
        }
        .onChange(of: activeIndex) { index in
            // 预加载当前 ±1 与后两条：提前建好播放器并 preroll 首段，相邻缩略图同步入内存。
            FlashVideoAssetCache.shared.prewarmNeighbors(in: store.items, around: index)
            FlashThumbnailCache.shared.prefetchNeighbors(in: store.items, around: index)
            // 滑到倒数第四条就续页
            if index >= store.items.count - 4 {
                Task {
                    await store.loadNext()
                    await MainActor.run {
                        FlashVideoAssetCache.shared.prewarmNeighbors(in: store.items, around: min(index + 2, max(store.items.count - 1, 0)))
                        FlashThumbnailCache.shared.prefetchNeighbors(in: store.items, around: min(index + 2, max(store.items.count - 1, 0)))
                    }
                }
            }
        }
        .onChange(of: store.items.count) { _ in
            guard store.items.indices.contains(activeIndex) else { return }
            FlashVideoAssetCache.shared.prewarmNeighbors(in: store.items, around: activeIndex)
            FlashThumbnailCache.shared.prefetchNeighbors(in: store.items, around: activeIndex)
        }
    }

    // MARK: 列表
    private func feed(page: CGSize, bottomSafe: CGFloat, topSafe: CGFloat) -> some View {
        ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(Array(store.items.enumerated()), id: \.element.id) { index, item in
                    FlashCell(
                        item: item,
                        isActive: index == activeIndex,
                        isMuted: isMuted,
                        bottomSafe: bottomSafe,
                        onRefresh: refreshByShuffle,
                        topSafe: topSafe,
                        showsPersistentChrome: false
                    )
                    .frame(width: page.width, height: page.height)
                    .clipped()
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: CellCenterKey.self,
                                value: [index: proxy.frame(in: .global).midY]
                            )
                        }
                    )
                }
            }
            .modifier(TargetLayout())
        }
        .modifier(PagingBehavior())
        // 滚动视图忽略安全区后可视高度正好等于整屏，页边界才不会错位
        .ignoresSafeArea()
        // 旋转会改变可视高度，重新吸附到当前条，避免两条同屏
        .onChange(of: page.height) { _ in
            guard store.items.indices.contains(activeIndex) else { return }
            proxy.scrollTo(store.items[activeIndex].id, anchor: .top)
        }
        // 每次重排换身份，滚动位置回到第一条
        .id(feedToken)
        }
    }

    // MARK: 进入页面：随机抽取新一页并完全打乱，不重复已展示过的视频
    private func enterPage() {
        store.reshuffle()
        Task {
            await store.refreshRandom()
            await MainActor.run { reseed() }
            FlashVideoAssetCache.shared.prewarmNeighbors(in: store.items, around: 0)
            FlashThumbnailCache.shared.prefetchNeighbors(in: store.items, around: 0)
        }
    }

    /// 左上角刷新：重新随机抽取页面、打乱并排除已展示内容，回到第一条
    private func refreshByShuffle() {
        guard !store.isLoading else { return }
        Haptics.press()
        Task {
            await store.refreshRandom()
            await MainActor.run { reseed() }
            FlashVideoAssetCache.shared.prewarmNeighbors(in: store.items, around: 0)
            FlashThumbnailCache.shared.prefetchNeighbors(in: store.items, around: 0)
        }
    }

    /// 完全随机：每次冷启动、每次切回本页都重排，并回到第一条
    private func reseed() {
        store.reshuffle()
        activeIndex = 0
        feedToken = UUID()
    }

    // MARK: 自动刷新（读取设置页「快闪更新间隔」）
    private func autoRefreshLoop() async {
        while !Task.isCancelled {
            await MainActor.run { checkAutoRefresh() }
            try? await Task.sleep(nanoseconds: 60_000_000_000)
        }
    }

    private func checkAutoRefresh() {
        let defaults = UserDefaults.standard
        let hours = defaults.integer(forKey: "PeachFlashAutoRefreshHoursKey")
        guard hours > 0 else { return }
        let key = "PeachFlashLastAutoRefreshAt"
        let now = Date().timeIntervalSince1970
        let last = defaults.double(forKey: key)
        if last <= 0 {
            defaults.set(now, forKey: key)
            return
        }
        guard now - last >= Double(hours) * 3600 else { return }
        defaults.set(now, forKey: key)
        Task {
            await store.refreshFromScratch()
            await MainActor.run { reseed() }
        }
    }

    // MARK: 占位与错误
    private var placeholder: some View {
        VStack(spacing: Space.md) {
            if store.isLoading {
                ProgressView().tint(.primary)
                Text("正在加载")
                    .font(.callout)
                    .foregroundStyle(TextColor.secondary)
            } else if let error = store.errorText {
                Image(systemName: "wifi.exclamationmark")
                    .font(.largeTitle)
                    .foregroundStyle(TextColor.secondary)
                Text(error)
                    .font(.callout)
                    .foregroundStyle(TextColor.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Space.margin)
                Button("重试") {
                    Task { await store.retry() }
                }
                .buttonStyle(.borderedProminent)
            } else {
                Text("暂无内容")
                    .font(.callout)
                    .foregroundStyle(TextColor.secondary)
            }
        }
    }

    // MARK: 状态
    private func updateActive(_ centers: [Int: CGFloat], mid: CGFloat) {
        guard let best = centers.min(by: {
            abs($0.value - mid) < abs($1.value - mid)
        })?.key else { return }
        if best != activeIndex {
            activeIndex = best
        }
    }

    /// 走 ambient：静音键有效，不打断用户正在听的音乐
    private func configureAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
    }
}

// MARK: - 全屏外壳
/// 视频要铺到状态栏与底栏之下，安全区交给 FlashSection 内部自己算
public struct FlashChrome: ViewModifier {
    @Environment(\.verticalSizeClass) private var vSize

    public init() {}

    public func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .toolbar(.hidden, for: .navigationBar)
        } else {
            content
        }
    }
}

// MARK: - 横屏隐藏底栏
private struct FlashTabBar: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.toolbar(hidden ? .hidden : .visible, for: .tabBar)
        } else {
            content
        }
    }
}

// MARK: - 居中检测
private struct CellCenterKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

// MARK: - iOS 17 分页
private struct TargetLayout: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.scrollTargetLayout()
        } else {
            content
        }
    }
}

private struct PagingBehavior: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.scrollTargetBehavior(.paging)
        } else {
            content
        }
    }
}