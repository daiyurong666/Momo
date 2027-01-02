import SwiftUI
import Combine
import Foundation
import MOMDesign
import MOMPeach
import MOMJav

// MARK: - 5.1 媒体库首页（翻牌 Hero + 继续播放 + 随机）
/// 对齐 5.1 `MediaLibraryViewController` / `PeachHeroCarouselView`：
/// - 顶部左侧「翻牌」+ 副标题，右侧「库」92×44 液态玻璃胶囊（已删除「清单」按钮）
/// - 中间三张金边海报卡，无数据时始终展示三张中性占位卡（中心卡「MOMO / 暂无封面」）
/// - 媒体库首页只展示已刮削封面，不展示待入库/待刮削等中间态信息
/// - 底部居中 200×50「立即开抽」按钮（空池禁用，缩放到 0.42 不透明度）
struct LibrarySection: View {
    @StateObject private var library = PeachLibraryStore.shared
    /// Hero 三卡唯一状态源：引用类型由 SwiftUI 长期持有，三路独立随机换面任务只更新卡面数据；
    /// 每张卡的上下浮动由自身 SwiftUI 原生弹簧动画驱动（Core Animation 渲染），不再用 TimelineView 逐帧重算。
    @StateObject private var heroEngine = HeroDeckEngine()
    @State private var randomCards: [PeachLibraryItem] = []
    @State private var showDraw = false
    @State private var luckyDetailID: String?
    @State private var luckyJavItem: JavItem?
    @State private var javFlipItems: [JavItem] = []
    @State private var javFlipLoading = false
    @State private var javFlipError: String?
    @State private var javFlipLoaded = false
    @AppStorage("PeachFlipSourceIsDiscovery") private var flipFromDiscovery = false
    @Namespace private var zoomNamespace

    private let heroVisibleIdentifiersKey = "PeachHeroVisibleIdentifiers.v1"

    private var scrapedPool: [PeachLibraryItem] {
        let scraped = library.scrapedItems
        if !scraped.isEmpty { return scraped }
        return library.items.filter { $0.status == .scraped }
    }

    private static let javSyntheticPrefix = "javrank:"

    private var javSyntheticPool: [PeachLibraryItem] {
        javFlipItems.map(Self.syntheticJavItem)
    }

    private func javItem(forSyntheticID id: String) -> JavItem? {
        guard id.hasPrefix(Self.javSyntheticPrefix) else { return nil }
        return javFlipItems.first { Self.javSyntheticPrefix + $0.id == id }
    }

    /// 将 JavRanking 条目映射为媒体库 Hero/抽奖通用的 PeachLibraryItem。
    /// `autoCropEnabled = true` 让封面逐帧走 `PeachCoverCropRules.autoCropped`（正封折痕 + 宽 DVD 切右半 + 黑边裁除）。
    private static func syntheticJavItem(_ item: JavItem) -> PeachLibraryItem {
        let rid = javSyntheticPrefix + item.id
        let code = item.code.isEmpty ? item.identifier : item.code
        let title = item.title.isEmpty ? (code.isEmpty ? item.displayTitle : code) : item.title
        let record = PeachMediaRecord(
            id: rid,
            source: .local,
            path: item.detailURLString,
            name: title,
            fileExtension: "mp4",
            directoryIdentifier: "javranking",
            remoteIdentifier: item.identifier
        )
        var metadata = PeachMediaMetadata(
            id: rid,
            normalizedTitle: title,
            normalizedNumber: code,
            title: title,
            releaseDate: item.releaseDate,
            posterURLString: item.coverURLString,
            actorNames: item.actors,
            sourceName: "JavRanking"
        )
        metadata.plot = item.synopsis
        metadata.confidence = 1
        metadata.adultVerified = true
        metadata.ageKnown = true
        metadata.minimumPerformerAge = 18
        return PeachLibraryItem(
            record: record,
            metadata: metadata,
            status: .scraped,
            localPosterPath: "",
            autoCropEnabled: true
        )
    }

    private var heroPool: [PeachLibraryItem] {
        if flipFromDiscovery { return javSyntheticPool }
        let eligible = PeachMediaRandom.eligibleItems(library.items)
        if !eligible.isEmpty { return eligible }
        return scrapedPool
    }

    private var randomPool: [PeachLibraryItem] {
        if flipFromDiscovery { return javSyntheticPool }
        let eligible = PeachMediaRandom.eligibleItems(library.items)
        if !eligible.isEmpty { return eligible }
        return scrapedPool
    }

    var body: some View {
        let _ = StartupTrace.mark("LibrarySection.body 求值")
        Group {
            if #available(iOS 16.0, *) {
                NavigationStack { root }
            } else {
                NavigationView { root }
                    .navigationViewStyle(.stack)
            }
        }
    }

    private var root: some View {
        ZStack {
            // 背景必须在根页内部可见层；放在 NavigationStack 外会被导航容器黑底盖住。
            DynamicBackground()
                .ignoresSafeArea()

            GeometryReader { geo in
                let heroHeight = min(max(geo.size.height * 0.74, 520), 620)
                ScrollView {
                    VStack(spacing: 20) {
                        heroView(height: heroHeight)
                        continueSection
                        randomSection
                    }
                    .padding(.bottom, Space.xxxl)
                }
                .momScrollDismissKeyboard()
            }
        }
        .libraryNavigationHidden()
        .showsTabBar()
        .onAppear {
            StartupTrace.mark("LibrarySection.onAppear")
            refreshPools()
            heroEngine.activate(pool: heroPool, savedIDs: savedHeroIDs())
            prepareJavFlipIfNeeded()
        }
        .onDisappear {
            heroEngine.deactivate()
        }
        .onChange(of: library.items.count) { _ in
            refreshPools()
        }
        .onChange(of: flipFromDiscovery) { _ in
            heroEngine.reset()
            prepareJavFlipIfNeeded()
            refreshPools()
        }
        .onChange(of: javFlipItems.count) { _ in
            if flipFromDiscovery { refreshPools() }
        }
        .background(
            PeachLuckyDrawPresenter(
                isPresented: $showDraw,
                customPool: flipFromDiscovery ? javSyntheticPool : nil
            ) { item in
                if let jav = javItem(forSyntheticID: item.id) {
                    luckyJavItem = jav
                    luckyDetailID = item.id
                } else {
                    luckyJavItem = nil
                    luckyDetailID = item.id
                }
            }
        )
        .background(
            NavigationLink(
                isActive: Binding(
                    get: { luckyDetailID != nil || luckyJavItem != nil },
                    set: { active in
                        if !active {
                            luckyDetailID = nil
                            luckyJavItem = nil
                        }
                    }
                )
            ) {
                if let jav = luckyJavItem {
                    JavDetailView(item: jav)
                } else if let id = luckyDetailID {
                    PeachDetailView(itemID: id)
                }
            } label: {
                EmptyView()
            }
            .hidden()
        )
    }

    // MARK: Hero（5.1 PeachHeroCarouselView 几何）

    private var heroHeader: some View {
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 2) {
                Text("翻牌")
                    .font(.largeTitle.weight(.heavy))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.leading, 20)
            .padding(.top, 8)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                heroLibraryLink
            }
            .padding(.trailing, 16)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 62, alignment: .top)
    }

    private func heroView(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            // 标题/按钮层级高于卡片区，卡片区严格裁剪在 header 下方，滚动或翻牌时不会画到「翻牌」文字上。
            heroHeader
                .zIndex(3)

            heroDeck
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .zIndex(1)

            Button {
                showDraw = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                    Text("立即开抽")
                }
                .font(.headline.weight(.semibold))
                .foregroundStyle(heroPool.isEmpty ? Color.primary : Color(hex: 0x241703))
                .frame(width: 200, height: 50)
                .modifier(HeroDrawGlassPill(enabled: !heroPool.isEmpty))
                .contentShape(Capsule())
            }
            .buttonStyle(.momRowPress)
            .disabled(heroPool.isEmpty)
            .opacity(heroPool.isEmpty ? 0.42 : 1)
            .accessibilityLabel(heroPool.isEmpty ? "立即开抽，暂无可用影片" : "立即开抽")
            .padding(.bottom, 4)
            .zIndex(3)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .top)
        .clipped()
    }

    private var heroLibraryLink: some View {
        NavigationLink {
            PeachPerformerLibraryScreen()
                .momZoomDestination(id: "library-performer-library", in: zoomNamespace)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2")
                Text("库")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(width: 92, height: 44)
            .modifier(LibraryGlassPill())
            .contentShape(Capsule())
            .momZoomCapsuleSource(id: "library-performer-library", in: zoomNamespace, height: 44)
        }
        .buttonStyle(.momRowPress)
        .accessibilityLabel("打开女优作品库")
    }

    /// 始终三张卡：三张卡不再各自浮动，而是放在同一个容器里做统一、连续的「无级浮动」：
    /// 由系统 `TimelineView(.animation)` 以 60fps 计算平滑正弦叠加位移，三张卡共享同一 offsetY，
    /// 没有随机分段、没有弹簧换向点，画面持续连续上下起伏。三路随机换面任务只更新卡面，
    /// 换面采用柔和的纵向漂移 + 缩放交叉溶解（不再做 3D 翻牌）。
    private var heroDeck: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let height = max(geo.size.height, 1)
            let cards = heroEngine.cards
            let isEmpty = cards.allSatisfy { $0.item == nil }
            ZStack {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                    let floatY = heroUnifiedFloatOffset(at: timeline.date.timeIntervalSinceReferenceDate)
                    ZStack {
                        ForEach(0..<3, id: \.self) { index in
                            let card = cards.indices.contains(index) ? cards[index] : HeroCardState.placeholder()
                            let slot = heroSlot(index: index, width: width, height: height)
                            ZStack {
                                if let item = card.item {
                                    NavigationLink {
                                        Group {
                                            if let jav = javItem(forSyntheticID: item.id) {
                                                JavDetailView(item: jav)
                                            } else {
                                                PeachMediaDetailScreen(itemID: item.id)
                                            }
                                        }
                                        .momZoomDestination(id: "hero-\(index)-\(item.id)", in: zoomNamespace)
                                    } label: {
                                        heroCard(item)
                                            .frame(width: slot.size.width, height: slot.size.height)
                                            .momZoomSource(id: "hero-\(index)-\(item.id)", in: zoomNamespace, cornerRadius: 18)
                                            .rotationEffect(.radians(slot.angle))
                                    }
                                    .buttonStyle(.momRowPress)
                                    .id(item.id)
                                    .transition(heroPosterSwapTransition)
                                } else {
                                    NeutralHeroPoster(variant: index)
                                        .frame(width: slot.size.width, height: slot.size.height)
                                        .rotationEffect(.radians(slot.angle))
                                        .transition(.opacity)
                                        .accessibilityHidden(true)
                                }
                            }
                            .animation(heroPosterSwapAnimation, value: card.item?.id)
                            .position(x: slot.center.x, y: slot.center.y)
                            .zIndex(slot.isCenter ? 3 : Double(index))
                        }
                    }
                    .frame(width: width, height: height)
                    .offset(y: floatY)
                }
                .frame(width: width, height: height)
            }
            .frame(width: width, height: height)
            .clipped()
            .overlay(alignment: .bottom) {
                if isEmpty {
                    Text("中性占位封面 · 添加影片后随机翻牌")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(TextColor.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.bottom, 2)
                }
            }
        }
        .clipped()
    }

    /// 三张卡片统一使用的无级浮动曲线：两个低频正弦叠加，无分段、无换向点、无随机跳变。
    private func heroUnifiedFloatOffset(at time: TimeInterval) -> CGFloat {
        let primary = sin(time * 1.12) * 9.0
        let secondary = sin(time * 0.43 + 0.8) * 3.0
        return CGFloat(primary + secondary)
    }

    private var heroPosterSwapAnimation: Animation {
        // 柔和交叉溶解 + 轻微纵向漂移与缩放，替代原来突兀的 82° 3D 翻牌。
        .spring(response: 0.62, dampingFraction: 0.86, blendDuration: 0.18)
    }

    private var heroPosterSwapTransition: AnyTransition {
        .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 1.045, anchor: .center))
                .combined(with: .offset(y: 12)),
            removal: .opacity
                .combined(with: .scale(scale: 0.94, anchor: .center))
                .combined(with: .offset(y: -12))
        )
    }

    private func heroCard(_ item: PeachLibraryItem) -> some View {
        ZStack(alignment: .topLeading) {
            PeachFillImage(item: item, cornerRadius: 18)
            Text(displayCode(item))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.62)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color(white: 0.12).opacity(0.62)))
                .padding(8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color(hex: 0xF0B246).opacity(0.62), lineWidth: 1)
        )
        .shadow(color: Color.primary.opacity(0.22), radius: 12, x: 0, y: 8)
        .accessibilityLabel(displayCode(item))
    }

    private func heroSlot(index: Int, width: CGFloat, height: CGFloat) -> HeroSlot {
        let groupWidth = min(width, 520)
        let groupOrigin = (width - groupWidth) * 0.5
        // 精确对齐 5.1 PeachHeroCarouselView：usableH = height - 20；中心 y = (height - 中心高)/2；侧卡下移 9pt。
        let centerWidth = min(216.0, min(groupWidth * 0.54, max(80.0, (height - 20.0) / 1.52)))
        let centerHeight = centerWidth * 1.52
        let sideWidth = centerWidth * 0.72
        let sideHeight = centerHeight * 0.90
        let sideAngle = 0.10
        let rotatedSideWidth = abs(sideWidth * cos(sideAngle)) + abs(sideHeight * sin(sideAngle))
        let sideOffset = max(groupWidth * 0.24, rotatedSideWidth * 0.5 + 14)
        let centers = [groupOrigin + sideOffset, groupOrigin + groupWidth * 0.50, groupOrigin + groupWidth - sideOffset]
        let angles = [-sideAngle, 0.0, sideAngle]
        let centerSlot = index == 1
        let size = centerSlot ? CGSize(width: centerWidth, height: centerHeight) : CGSize(width: sideWidth, height: sideHeight)
        // 5.1 PeachHeroCarouselView setCardFrames:
        // origin.y = (height - size.height) * 0.5 + (center ? 0 : 9);
        // slot.center = origin + size / 2。此前漏加 size.height * 0.5，把“顶部原点”当成“中心点”，
        // 导致三张卡整体上移半个卡高，被卡片区顶部裁掉。
        let originY = (height - size.height) * 0.5 + (centerSlot ? 0 : 9)
        return HeroSlot(
            center: CGPoint(x: centers[index], y: originY + size.height * 0.5),
            size: size,
            angle: angles[index],
            isCenter: centerSlot
        )
    }

    // MARK: 继续播放

    private var continueSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack {
                Text("继续播放")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.margin)

            GlassCard(radius: Radius.card, padding: Space.md) {
                Text("暂无继续播放记录")
                    .font(.subheadline)
                    .foregroundStyle(TextColor.secondary)
            }
            .padding(.horizontal, Space.margin)
        }
    }

    private var randomSection: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack {
                Text("随机")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Button {
                    refreshRandom()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                        Text("换一批")
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(TextColor.secondary)
                }
                .buttonStyle(.momRowPress)
                .disabled(randomPool.isEmpty)
                .opacity(randomPool.isEmpty ? 0.4 : 1)
                .accessibilityLabel("随机更换四部影片")
            }
            .padding(.horizontal, Space.margin)

            if randomCards.isEmpty {
                GlassCard(radius: Radius.card, padding: Space.lg) {
                    Text("暂无可用封面")
                        .font(.subheadline)
                        .foregroundStyle(TextColor.secondary)
                        .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, Space.margin)
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)
                    ],
                    spacing: 12
                ) {
                    ForEach(randomCards) { item in
                        NavigationLink {
                            Group {
                                if let jav = javItem(forSyntheticID: item.id) {
                                    JavDetailView(item: jav)
                                } else {
                                    PeachMediaDetailScreen(itemID: item.id)
                                }
                            }
                            .momZoomDestination(id: "random-\(item.id)", in: zoomNamespace)
                        } label: {
                            randomCard(item)
                                .momZoomSource(id: "random-\(item.id)", in: zoomNamespace)
                        }
                        .buttonStyle(.momRowPress)
                    }
                }
                .padding(.horizontal, Space.margin)
            }
        }
    }

    private func randomCard(_ item: PeachLibraryItem) -> some View {
        Color.clear
            .aspectRatio(0.724, contentMode: .fit)
            .overlay(PeachFillImage(item: item, cornerRadius: 14))
            .overlay(alignment: .topLeading) {
                Text(displayCode(item))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color(white: 0.12).opacity(0.62)))
                    .padding(8)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityLabel("番号 \(displayCode(item))")
    }

    // MARK: 数据

    private func displayCode(_ item: PeachLibraryItem) -> String {
        if !item.metadata.normalizedNumber.isEmpty { return item.metadata.normalizedNumber }
        let parsed = PeachFilenameCodeRules.code(fromFileName: item.record.name)
        return parsed.isEmpty ? "番号未识别" : parsed
    }

    private func prepareJavFlipIfNeeded() {
        guard flipFromDiscovery else { return }
        if javFlipItems.isEmpty, let snapshot = JavFeedSnapshotStore.load(key: JavFeedSnapshotStore.flipKey) {
            javFlipItems = snapshot.items
            javFlipError = nil
            refreshPools()
            if Date().timeIntervalSince(snapshot.savedAt) < 300 {
                javFlipLoaded = true
                return
            }
        }
        guard !javFlipLoading else { return }
        if javFlipLoaded, !javFlipItems.isEmpty { return }
        javFlipLoading = true
        javFlipError = nil
        Task { @MainActor in
            defer { javFlipLoading = false }
            do {
                let page = try await JavService.shared.list(
                    source: .javranking,
                    categoryURLString: JavSourceKind.javranking.defaultCategories[0].urlString,
                    page: 1,
                    query: ""
                )
                guard !page.items.isEmpty else { throw JavError.empty("JavRanking 返回空列表") }
                javFlipItems = page.items
                javFlipLoaded = true
                javFlipError = nil
                JavFeedSnapshotStore.saveFlipItems(page.items)
                await Task.yield()
                guard flipFromDiscovery else { return }
                refreshPools()
            } catch {
                javFlipError = error.localizedDescription
                if javFlipItems.isEmpty {
                    javFlipError = "JAV 来源加载失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func savedHeroIDs() -> [String] {
        UserDefaults.standard.stringArray(forKey: heroVisibleIdentifiersKey) ?? []
    }

    private func refreshPools() {
        let hero = heroPool
        heroEngine.sync(pool: hero, savedIDs: savedHeroIDs())
        guard !hero.isEmpty else {
            randomCards = []
            return
        }
        let validIDs = Set(hero.map(\.id))
        let randomValid = !randomCards.isEmpty && randomCards.allSatisfy { validIDs.contains($0.id) }
        if !randomValid {
            randomCards = PeachMediaRandom.select(from: hero, count: min(4, hero.count), excluding: [])
        }
    }

    private func refreshRandom() {
        let pool = randomPool
        guard !pool.isEmpty else { return }
        let next = PeachMediaRandom.select(from: pool, count: min(4, pool.count), excluding: randomCards)
        withAnimation(Motion.standard) {
            randomCards = next
        }
    }
}

private struct HeroCardState: Equatable {
    var item: PeachLibraryItem?

    static func placeholder() -> HeroCardState {
        HeroCardState(item: nil)
    }
}

/// Hero 三卡状态引擎：只负责三张卡面、卡池同步与三路独立随机换面任务。
/// 浮动动画由 `heroDeck` 中三张卡共享的系统 `TimelineView(.animation)` 统一驱动，
/// 引擎不逐帧计算、不持有隐式动画事务，也不读取场景状态或减弱动态效果开关。
private final class HeroDeckEngine: ObservableObject {
    @Published private(set) var cards: [HeroCardState]
    private let intervalRange: ClosedRange<Double> = 4.2...8.0
    private let visibleIdentifiersKey = "PeachHeroVisibleIdentifiers.v1"
    private var pool: [PeachLibraryItem] = []
    private var savedIDs: [String] = []
    private var isActive = false
    private var generation = 0
    private var cycleTasks: [Task<Void, Never>] = []

    init() {
        self.cards = (0..<3).map { _ in HeroCardState.placeholder() }
    }

    func activate(pool newPool: [PeachLibraryItem], savedIDs newSavedIDs: [String]) {
        isActive = true
        apply(pool: newPool, savedIDs: newSavedIDs)
        ensureCycles()
    }

    func deactivate() {
        isActive = false
        generation &+= 1
        stopCycles()
    }

    func reset() {
        generation &+= 1
        stopCycles()
        pool = []
        var updated = cards
        for index in updated.indices {
            updated[index].item = nil
        }
        cards = updated
    }

    func sync(pool newPool: [PeachLibraryItem], savedIDs newSavedIDs: [String]) {
        apply(pool: newPool, savedIDs: newSavedIDs)
        ensureCycles()
    }

    // MARK: 池与卡面同步

    private func apply(pool newPool: [PeachLibraryItem], savedIDs newSavedIDs: [String]) {
        pool = newPool
        savedIDs = newSavedIDs
        var updated = cards
        let byID = Dictionary(newPool.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in updated.indices {
            if let item = updated[index].item {
                updated[index].item = byID[item.id]
            }
        }
        if newPool.isEmpty {
            for index in updated.indices {
                updated[index].item = nil
            }
        } else if updated.allSatisfy({ $0.item == nil }) {
            let selection = seedSelection()
            for index in updated.indices where selection.indices.contains(index) {
                updated[index].item = selection[index]
            }
        } else {
            for index in updated.indices where updated[index].item == nil {
                let otherIDs = Set(updated.enumerated().filter { $0.offset != index }.compactMap { $0.element.item?.id })
                let candidates = newPool.filter { !otherIDs.contains($0.id) }
                if let item = (candidates.isEmpty ? newPool : candidates).randomElement() {
                    updated[index].item = item
                }
            }
        }
        if updated != cards {
            let previousIDs = cards.compactMap { $0.item?.id }
            cards = updated
            if cards.compactMap({ $0.item?.id }) != previousIDs {
                persistVisibleIDs()
            }
        }
    }

    private func seedSelection() -> [PeachLibraryItem] {
        let byID = Dictionary(pool.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var selection: [PeachLibraryItem] = []
        for identifier in savedIDs where selection.count < 3 {
            if let item = byID[identifier], !selection.contains(where: { $0.id == item.id }) {
                selection.append(item)
            }
        }
        if selection.count < 3 {
            let fill = PeachMediaRandom.select(from: pool, count: min(3 - selection.count, pool.count), excluding: selection)
            for item in fill where selection.count < 3 && !selection.contains(where: { $0.id == item.id }) {
                selection.append(item)
            }
        }
        var cursor = 0
        while selection.count < 3, !pool.isEmpty, cursor < pool.count * 4 {
            selection.append(pool[cursor % pool.count])
            cursor += 1
        }
        return selection
    }

    private func persistVisibleIDs() {
        let ids = cards.compactMap { $0.item?.id }
        guard !ids.isEmpty else { return }
        UserDefaults.standard.set(ids, forKey: visibleIdentifiersKey)
    }

    // MARK: 三路独立随机换面

    private func ensureCycles() {
        guard isActive else { return }
        if pool.count > 1 {
            if cycleTasks.isEmpty { startCycles() }
        } else if !cycleTasks.isEmpty {
            stopCycles()
        }
    }

    private func startCycles() {
        stopCycles()
        generation &+= 1
        let token = generation
        for index in 0..<3 {
            let task = Task { @MainActor [weak self] in
                var delay = Double(index) * 0.55 + Double.random(in: 1.2...2.4)
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    } catch {
                        break
                    }
                    guard let self, self.isActive, self.generation == token else { break }
                    self.beginSwap(at: index)
                    delay = Double.random(in: self.intervalRange)
                }
            }
            cycleTasks.append(task)
        }
    }

    private func stopCycles() {
        for task in cycleTasks { task.cancel() }
        cycleTasks.removeAll()
    }

    private func beginSwap(at index: Int) {
        guard pool.count > 1, cards.indices.contains(index) else { return }
        let current = cards[index].item?.id
        let otherIDs = Set(cards.enumerated().filter { $0.offset != index }.compactMap { $0.element.item?.id })
        let candidates = pool.filter { $0.id != current }
        guard !candidates.isEmpty else { return }
        let distinct = candidates.filter { !otherIDs.contains($0.id) }
        guard let next = (distinct.isEmpty ? candidates : distinct).randomElement() else { return }
        var updated = cards
        updated[index].item = next
        cards = updated
        persistVisibleIDs()
    }
}

private struct HeroSlot {
    let center: CGPoint
    let size: CGSize
    let angle: Double
    let isCenter: Bool
}

// MARK: - 5.1 中性占位封面（PeachAnimatedPosterView 几何比例）

private struct NeutralHeroPoster: View {
    let variant: Int
    @Environment(\.colorScheme) private var scheme

    /// 三张中性占位封面在浅色 / 深色模式下分别使用明确不同的色相：
    /// 0 紫蓝、1 薄荷青、2 琥珀玫瑰。
    private var palette: [Color] {
        if scheme == .dark {
            switch variant % 3 {
            case 0: return [Color(hex: 0x2C1D4F), Color(hex: 0x192B5C), Color(hex: 0x10121E)]
            case 1: return [Color(hex: 0x0E3433), Color(hex: 0x184A34), Color(hex: 0x0E1B1A)]
            default: return [Color(hex: 0x4A2A12), Color(hex: 0x3A1C33), Color(hex: 0x1C1218)]
            }
        } else {
            switch variant % 3 {
            case 0: return [Color(hex: 0xE3D8FF), Color(hex: 0xC9DBFF), Color(hex: 0xD8D2F0)]
            case 1: return [Color(hex: 0xCDEFE2), Color(hex: 0xBFE7EA), Color(hex: 0xD1E7D5)]
            default: return [Color(hex: 0xFFE2BF), Color(hex: 0xF6C9CF), Color(hex: 0xEAD3E4)]
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: palette,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                ZStack {
                    ForEach(0..<3, id: \.self) { ring in
                        let grow = CGFloat(ring) * w * 0.22
                        Circle()
                            .stroke(
                                Color.white.opacity(scheme == .dark ? 0.075 : 0.34),
                                lineWidth: 1
                            )
                            .frame(width: max(1, w * 0.76 + grow), height: max(1, w * 0.76 + grow))
                    }
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white.opacity(scheme == .dark ? 0.055 : 0.19))
                        .frame(width: w * 0.257, height: w * 0.357)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color(hex: 0xE8B24C).opacity(0.78), lineWidth: 1)
                        )
                }
                .frame(maxWidth: .infinity)
                .position(x: w * 0.5, y: h * 0.49)

                VStack(spacing: max(2, h * 0.022)) {
                    Text("MOMO")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(scheme == .dark ? Color.white.opacity(0.88) : Color.primary.opacity(0.82))
                        .lineLimit(1)
                    Text("暂无封面")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(scheme == .dark ? Color.white.opacity(0.56) : Color.primary.opacity(0.56))
                        .lineLimit(1)
                }
                .position(x: w * 0.5, y: h * 0.72)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color(hex: 0xE8B24C).opacity(0.86), lineWidth: 1)
            )
            .shadow(color: Color(red: 0, green: 0, blue: 0).opacity(scheme == .dark ? 0.35 : 0.16), radius: 12, x: 0, y: 8)
        }
    }
}

// MARK: - 5.1 媒体库顶部隐藏导航栏（子页面仍可使用系统返回）

private struct LibraryNavigationHidden: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.toolbar(.hidden, for: .navigationBar)
        } else {
            content.navigationBarHidden(true)
        }
    }
}

private extension View {
    func libraryNavigationHidden() -> some View {
        modifier(LibraryNavigationHidden())
    }
}

// MARK: - 原生液态玻璃胶囊

private struct LibraryGlassPill: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    Capsule().fill(scheme == .dark ? Color(hex: 0x1E1E24) : Color(hex: 0xFFFFFF))
                )
                .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

private struct HeroDrawGlassPill: ViewModifier {
    let enabled: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    private let gold = Color(hex: 0xF2BC55)

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    Capsule().fill(enabled
                                   ? gold.opacity(scheme == .dark ? 0.92 : 0.88)
                                   : (scheme == .dark ? Color(hex: 0x1E1E24) : Color(hex: 0xFFFFFF)))
                )
                .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
        } else if #available(iOS 26.0, *) {
            if enabled {
                content.glassEffect(.regular.tint(gold).interactive(), in: Capsule())
            } else {
                content.glassEffect(.regular, in: Capsule())
            }
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().fill(enabled ? gold.opacity(0.46) : Color.clear))
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                .clipShape(Capsule())
        }
    }
}
