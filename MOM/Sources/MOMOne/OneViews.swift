import SwiftUI
import UIKit
import MOMDesign
import MOMGoSpeed
import MOMSecurity

// MARK: - 入口

public struct OneSection: View {
    @StateObject private var store = OneStore.shared
    @Environment(\.accessibilityReduceMotion) private var momReduceMotion
    @State private var showAccount = false
    @State private var showMonthPicker = false
    @State private var showSpeed = false
    @State private var searchText = ""
    @State private var activeSearchKeyword = ""
    @State private var searchResults: [OneArticle] = []
    @State private var isSearchLoading = false
    @State private var searchToken = UUID()
    @Namespace private var zoomNamespace

    private let embeddedInParentNavigation: Bool
    private let parentZoomNamespace: Namespace.ID?

    /// 默认作为独立 Tab 使用；从发现页卡片进入时传 true，
    /// 由外层 NavigationView 提供容器，但系统返回按钮和系统导航栏都隐藏。
    public init(embeddedInParentNavigation: Bool = false, parentZoomNamespace: Namespace.ID? = nil) {
        self.embeddedInParentNavigation = embeddedInParentNavigation
        self.parentZoomNamespace = parentZoomNamespace
    }

    private var activeZoomNamespace: Namespace.ID {
        parentZoomNamespace ?? zoomNamespace
    }

    public var body: some View {
        Group {
            if embeddedInParentNavigation {
                // 与设置根页保持同一种导航形态：大标题、内容区内联顶部操作行，
                // 不覆写系统 interactivePop 手势代理；底栏只用宿主 hidesBottomBarWhenPushed 隐藏。
                chromedOneContent
                    .hidesTabBar()
            } else {
                MOMNavigationStack {
                    chromedOneContent
                }
                .navigationViewStyle(.stack)
            }
        }
        .task {
            await store.start()
            OneZoneStore.shared.preloadIfNeeded(using: store)
        }
        .sheet(isPresented: $showAccount) {
            OneAccountSheetHost {
                OneAccountView(store: store)
            }
        }
        .sheet(isPresented: $showMonthPicker) {
            OneMonthPickerSheet(store: store, isPresented: $showMonthPicker)
        }
        .sheet(isPresented: $showSpeed) {
            OneStartupSpeedSheet()
        }
    }

    /// 与设置根页一致：原生大标题 + 无自定义 toolbar / principal 项。
    /// iOS 27 从 inline/自定义顶栏页继续 push zoom 目标时，导航容器会把来源页缩成 0.92 倍直角卡片；
    /// 切回根页同款 large 形态并把品牌区、专区入口迁入滚动内容顶部，保证二级 zoom 走标准导航转场。
    private var chromedOneContent: some View {
        oneContent
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索 ONE"
            )
            .onSubmit(of: .search) {
                submitOneSearch()
            }
            .onChange(of: searchText) { newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    clearOneSearch()
                }
            }
            .navigationTitle("ONE")
            .navigationBarTitleDisplayMode(.inline)
    }

    private var oneContent: some View {
        ZStack {
            DynamicBackground()
                .ignoresSafeArea()

            // 与设置页一致：整页只有一个根 ScrollView，品牌区与卡片列表都在其中，
            // 不再固定 VStack 外壳包内嵌列表 ScrollView，避免作为二级 zoom 源页时整页缩小。
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        browseHeader
                            .id("one-scroll-top")
                        statusBanner
                        content
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .refreshable {
                    await store.refresh()
                }
                .momScrollDismissKeyboard()
                // 不在 onAppear 里回顶：从详情页返回时 onAppear 会再次触发，
                // 之前正是这里把列表拉回第一条。只在筛选变化时归零。
                .onChange(of: store.feedScrollKey) { _ in
                    resetFeedScroll(proxy)
                }
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        navTitleIcon {
                            proxy.momScrollToTop("one-scroll-top", reduceMotion: momReduceMotion)
                        }
                    }
                }
            }
        }
    }

    /// 顶部原生导航栏 ONE 图标；双击回到列表顶部。
    private func navTitleIcon(scrollToTop: @escaping () -> Void) -> some View {
        oneMark
            .frame(width: 52, height: 30)
            .clipped()
            .frame(width: 52, height: 44)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { scrollToTop() }
            .accessibilityLabel("ONE，双击回到顶部")
    }

    /// 分类行左侧「专区」入口：图标 + 文字、冷启动随机强调色前景与系统 zoom 源锚点。
    private var zoneEntryButton: some View {
        NavigationLink {
            OneZonesView(store: store)
                .momZoomDestination(id: "one-zones", in: activeZoomNamespace)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "rectangle.stack.fill")
                    .font(.footnote.weight(.semibold))
                Text("专区")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
            }
            .foregroundStyle(accentLabelColor)
            .frame(height: 36)
            .padding(.horizontal, 2)
            .contentShape(Capsule())
            .momZoomSource(id: "one-zones", in: activeZoomNamespace)
        }
        .buttonStyle(OneHeaderIconPressStyle())
        .accessibilityLabel("专区")
    }

    private var accentLabelColor: Color {
        AppAccent.current.accent
    }

    @ViewBuilder
    private var oneMark: some View {
        if let image = MOMSecureImage.named( "OneMark") {
            Image(uiImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFill()
                .foregroundStyle(.primary)
                .accessibilityLabel("ONE")
        } else {
            Text("ONE")
                .font(.caption.weight(.black))
                .foregroundStyle(.primary)
                .accessibilityLabel("ONE")
        }
    }

    /// 筛选行：已删除影视/点播按钮，只保留「分类 → 日历」；
    /// 分类胶囊常驻（加载封面阶段也不隐藏），避免顶部分类按钮闪现/消失。
    private var browseHeader: some View {
        HStack(spacing: 5) {
            zoneEntryButton
            categoryMenu
                .frame(maxWidth: .infinity)
            timeMenu
                .frame(maxWidth: .infinity)
            accountCapsule
        }
        .padding(.horizontal, Space.md)
        .padding(.top, Space.xs)
        .padding(.bottom, Space.sm)
        .frame(minHeight: 44)
        .background(Color.clear)
    }

    private var accountCapsule: some View {
        HStack(spacing: 0) {
            Button {
                showSpeed = true
            } label: {
                Image(systemName: "gearshape")
                    .momScaledFont(17, weight: .semibold)
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(OneHeaderIconPressStyle())
            .accessibilityLabel("设置")

            Button {
                showAccount = true
            } label: {
                Image(systemName: "person.crop.circle")
                    .momScaledFont(18, weight: .semibold)
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(OneHeaderIconPressStyle())
            .accessibilityLabel("账号")
        }
        .padding(.horizontal, 2)
        .modifier(OneChipSurface(selected: false))
    }

    /// 顶栏统一胶囊：图标 + 文字，避免分类/月份不同宽度。
    private func headerChip(icon: String, title: String, selected: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
            Text(title)
                .lineLimit(1)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.primary)
        .minimumScaleFactor(0.72)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .frame(height: 40)
        .modifier(OneChipSurface(selected: selected))
        .contentShape(Capsule())
    }

    /// 分类菜单来自合并整月快照的派生结果；同月切换只本地筛选，菜单项右侧显示真实条目数。
    /// 全部分类与具体分类计数为 0 时都不显示（入口在 contentCount == 0 时整体隐藏）。
    private var categoryMenu: some View {
        Menu {
            if store.contentCount > 0 {
                Button {
                    Task { await store.select(tag: nil) }
                } label: {
                    Label("全部分类 · \(store.contentCount)", systemImage: store.selectedTag == nil ? "checkmark" : "square.grid.2x2")
                }
            }

            if !store.availableTags.isEmpty {
                if store.contentCount > 0 {
                    Divider()
                }
                ForEach(store.availableTags) { tag in
                    Button {
                        Task { await store.select(tag: tag) }
                    } label: {
                        Label("\(tag.displayTitle) · \(store.categoryCount(for: tag))", systemImage: store.selectedTag?.id == tag.id ? "checkmark" : "tag")
                    }
                }
            }
        } label: {
            headerChip(
                icon: "tag",
                title: store.selectedTag?.displayTitle ?? "分类",
                selected: store.selectedTag != nil
            )
        }
        .buttonStyle(OneHeaderIconPressStyle())
        .tint(.primary)
        .accessibilityLabel("分类，当前\(store.selectedTag?.displayTitle ?? "全部分类")")
    }

    private var timeMenu: some View {
        Button {
            showMonthPicker = true
        } label: {
            headerChip(icon: "calendar", title: store.calendarChipTitle)
        }
        .buttonStyle(OneHeaderIconPressStyle())
        .tint(.primary)
        .accessibilityLabel("打开日历，当前\(store.calendarChipTitle)")
    }

    @ViewBuilder
    private var statusBanner: some View {
        if let error = store.errorText, !error.isEmpty {
            HStack(alignment: .top, spacing: Space.xs) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(StateColor.warning)
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("重试") {
                    Task { await store.retry() }
                }
                .font(.footnote.weight(.semibold))
            }
            .padding(Space.sm)
            .modifier(OneSettingsSurface())
            .padding(.horizontal, Space.margin)
            .padding(.bottom, Space.xs)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .idle, .loading:
            if activeSearchKeyword.isEmpty {
                VStack(spacing: Space.sm) {
                    ProgressView()
                    Text("正在连接 One…")
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 140)
                .padding(.bottom, 140)
            } else {
                oneSearchResultsView
            }

        case .failed(let message):
            VStack(spacing: Space.sm) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.largeTitle)
                    .foregroundStyle(TextColor.secondary)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                    .multilineTextAlignment(.center)
                Button("重新连接") {
                    Task { await store.retry() }
                }
                .buttonStyle(PressableStyle())
                .padding(.horizontal, Space.md)
                .padding(.vertical, Space.xs)
                .modifier(OneChipSurface(selected: true))
            }
            .padding(Space.margin)
            .padding(.top, 100)
            .padding(.bottom, 100)
            .frame(maxWidth: .infinity)

        case .ready:
            feedScroll
        }
    }

    private var feedScroll: some View {
        let scrollKey = store.feedScrollKey
        return VStack(alignment: .leading, spacing: Space.glassGroup) {
            // 顶部锚点：切换月份或分类后强制回到首卡，
            // 避免沿用旧滚动偏移把第一张大图截在顶栏下方。
            Color.clear
                .frame(height: 0)
                .id("one-feed-top")

            if !activeSearchKeyword.isEmpty {
                oneSearchResultsView
            } else if store.feed.isEmpty {
                emptyState
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                    Text(store.feedSectionTitle)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Text("\(store.contentCount) 部")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                        .monospacedDigit()
                }
                waterfall
                if store.isLoadingMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .padding(.vertical, Space.sm)
                }
            }
        }
        .padding(.horizontal, Space.margin)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.xxl)
        .background(
            MOMScrollOffsetBridge(
                currentOffset: { MOMScrollOffsetMemory.shared.offset(for: scrollKey) },
                onOffsetChange: { MOMScrollOffsetMemory.shared.set($0, for: scrollKey) }
            )
        )
        .id(scrollKey)
    }

    @MainActor
    private func submitOneSearch() {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            clearOneSearch()
            return
        }
        activeSearchKeyword = keyword
        isSearchLoading = true
        searchResults = []
        let token = UUID()
        searchToken = token
        Task { @MainActor in
            let results = await store.searchArticles(keyword: keyword, limit: 80)
            guard token == searchToken else { return }
            searchResults = results
            isSearchLoading = false
        }
    }

    @MainActor
    private func clearOneSearch() {
        searchToken = UUID()
        activeSearchKeyword = ""
        searchResults = []
        isSearchLoading = false
    }

    private var oneSearchResultsView: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(alignment: .firstTextBaseline) {
                Text("搜索“\(activeSearchKeyword)”")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if !isSearchLoading {
                    Text("\(searchResults.count) 部")
                        .font(.caption)
                        .foregroundStyle(TextColor.secondary)
                        .monospacedDigit()
                }
            }
            if isSearchLoading {
                HStack {
                    Spacer()
                    ProgressView()
                        .tint(Brand.accentText)
                    Spacer()
                }
                .padding(.vertical, Space.lg)
            } else if searchResults.isEmpty {
                Text("没有找到相关作品")
                    .font(.subheadline)
                    .foregroundStyle(TextColor.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Space.xl)
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(
                            .adaptive(minimum: 300, maximum: 420),
                            spacing: Space.sm,
                            alignment: .top
                        )
                    ],
                    alignment: .leading,
                    spacing: Space.sm
                ) {
                    ForEach(searchResults) { article in
                        feedLink(article)
                    }
                }
            }
        }
        .padding(.horizontal, Space.margin)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.xxl)
    }

    private func resetFeedScroll(_ proxy: ScrollViewProxy) {
        MOMScrollOffsetMemory.shared.set(0, for: store.feedScrollKey)
        DispatchQueue.main.async {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                proxy.scrollTo("one-feed-top", anchor: .top)
            }
        }
    }

    /// 封面宽度跟随页面：iPhone 单列大卡，iPad/横屏按最小 300pt 自动两列。
    private var waterfall: some View {
        LazyVGrid(
            columns: [
                GridItem(
                    .adaptive(minimum: 300, maximum: 420),
                    spacing: Space.sm,
                    alignment: .top
                )
            ],
            alignment: .leading,
            spacing: Space.sm
        ) {
            ForEach(store.feed) { article in
                feedLink(article)
            }
        }
    }

    private func feedLink(_ article: OneArticle) -> some View {
        NavigationLink {
            OneDetailView(store: store, seed: article)
                .momZoomDestination(id: "one-\(article.id)", in: activeZoomNamespace)
        } label: {
            OneArticleCard(
                store: store,
                article: article,
                zoomID: "one-\(article.id)",
                zoomNamespace: activeZoomNamespace
            )
            .id("video-\(article.id)")
        }
        .buttonStyle(PressableStyle())
        .simultaneousGesture(TapGesture().onEnded {
            store.prefetchDetailDependencies(seed: article)
        })
        .task {
            await store.loadMoreIfNeeded(current: article)
        }
    }

    private var emptyState: some View {
        VStack(spacing: Space.xs) {
            Image(systemName: "rectangle.stack")
                .font(.title)
                .foregroundStyle(TextColor.secondary)
            Text(emptyTitle)
                .font(.footnote)
                .foregroundStyle(TextColor.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.xxl)
    }

    private var emptyTitle: String {
        switch store.calendarMode {
        case .month: return "这个月还没有内容"
        case .day: return "这一天还没有内容"
        }
    }

    private static let monthMenuTitle: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月"
        return formatter
    }()

    private static let dayMenuTitle: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEE"
        return formatter
    }()

    private static let monthChipTitle: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月"
        return formatter
    }()

    private static let dayChipTitle: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M/d"
        return formatter
    }()
}

// MARK: - 半屏 Sheet

private struct OneHalfSheet: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        } else {
            content
                .background(OneSheetDetentBridge().frame(width: 0, height: 0))
        }
    }
}

/// 日历 Sheet：原生 graphical DatePicker 需要完整高度，iOS 16 默认 86% 并支持拉满。
private struct OneCalendarSheet: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .presentationDetents([.fraction(0.86), .large])
                .presentationDragIndicator(.visible)
        } else {
            content
                .modifier(OneExpandableHalfSheet())
        }
    }
}

/// 可上拉的半屏 Sheet：iOS 16 用 medium+large，iOS 15 桥接到 UISheetPresentationController。
private struct OneExpandableHalfSheet: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            content
                .background(OneExpandableSheetDetentBridge().frame(width: 0, height: 0))
        }
    }
}

private struct OneExpandableSheetDetentBridge: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        BridgeController()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    private final class BridgeController: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            configure()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            configure()
        }

        private func configure() {
            let sheet = (presentationController ?? parent?.presentationController) as? UISheetPresentationController
            sheet?.detents = [.medium(), .large()]
            sheet?.prefersGrabberVisible = true
        }
    }
}

/// iOS 15 的 UISheetPresentationController 同样支持 medium detent，补一个桥接。
private struct OneSheetDetentBridge: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController { Controller() }
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    private final class Controller: UIViewController {
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            let sheet = (presentationController ?? parent?.presentationController) as? UISheetPresentationController
            sheet?.detents = [.medium()]
            sheet?.prefersGrabberVisible = true
        }
    }
}

// MARK: - 视频日历（整月 / 按日）

/// 日历选择：整月沿用 12 个月网格；按日使用 iOS 原生 DatePicker.graphical，
/// 选到某一天后由 OneStore 在整月快照里按 publishedDay 归集当天视频。
private struct OneMonthPickerSheet: View {
    @ObservedObject var store: OneStore
    @Binding var isPresented: Bool
    @State private var year: Int
    @State private var mode: OneCalendarMode
    @State private var selectedDate: Date

    init(store: OneStore, isPresented: Binding<Bool>) {
        self.store = store
        _isPresented = isPresented
        _year = State(initialValue: Calendar.current.component(.year, from: store.selectedMonth))
        _mode = State(initialValue: store.calendarMode)
        let initialDay: Date
        if store.calendarMode == .day {
            initialDay = store.selectedDay
        } else if Calendar.current.isDate(store.selectedDay, equalTo: store.selectedMonth, toGranularity: .month) {
            initialDay = store.selectedDay
        } else {
            initialDay = store.selectedMonth
        }
        _selectedDate = State(initialValue: initialDay)
    }

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.locale = Locale(identifier: "zh_CN")
        value.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return value
    }

    private var latestMonth: Date { Self.startOfMonth(store.latestAvailableDate) }
    private var latestYear: Int { calendar.component(.year, from: latestMonth) }
    private var earliestYear: Int {
        store.monthDates.map { calendar.component(.year, from: $0) }.min() ?? latestYear
    }

    private var earliestDay: Date {
        let oldestMonth = store.monthDates.last ?? latestMonth
        return calendar.date(from: calendar.dateComponents([.year, .month], from: oldestMonth)) ?? oldestMonth
    }

    private var latestDay: Date {
        let maxDate = max(store.latestAvailableDate, store.selectedDay)
        return calendar.date(from: calendar.dateComponents([.year, .month, .day], from: maxDate)) ?? maxDate
    }

    var body: some View {
        VStack(spacing: 12) {
            titleRow
            Picker("日历粒度", selection: $mode) {
                Text("整月").tag(OneCalendarMode.month)
                Text("按日").tag(OneCalendarMode.day)
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("日历粒度")

            if mode == .month {
                monthHeader
                monthGrid
                Spacer(minLength: 0)
            } else {
                dayCalendar
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .modifier(OneCalendarSheet())
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .environment(\.calendar, calendar)
        .onChange(of: mode) { newMode in
            switch newMode {
            case .month:
                year = calendar.component(.year, from: store.selectedMonth)
            case .day:
                if calendar.component(.month, from: selectedDate) != calendar.component(.month, from: store.selectedMonth)
                    || calendar.component(.year, from: selectedDate) != calendar.component(.year, from: store.selectedMonth) {
                    selectedDate = store.selectedDay
                }
            }
        }
        .onChange(of: selectedDate) { newDate in
            guard mode == .day else { return }
            isPresented = false
            Task { await store.select(day: newDate) }
        }
    }

    private var titleRow: some View {
        HStack(spacing: 8) {
            Text("日历")
                .font(.headline)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            Button("完成") {
                isPresented = false
                guard mode == .day else { return }
                let chosen = selectedDate
                Task { await store.select(day: chosen) }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Brand.accentText)
        }
    }

    private var monthHeader: some View {
        HStack(spacing: 8) {
            Button { changeYear(-1) } label: {
                Image(systemName: "chevron.left")
                    .momScaledFont(14, weight: .semibold)
                    .frame(width: 34, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.momRowPress)
            .disabled(year <= earliestYear)
            .opacity(year <= earliestYear ? 0.35 : 1)
            .accessibilityLabel("上一年")

            Spacer(minLength: 0)

            Text("\(year)年")
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 0)

            Button { changeYear(1) } label: {
                Image(systemName: "chevron.right")
                    .momScaledFont(14, weight: .semibold)
                    .frame(width: 34, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.momRowPress)
            .disabled(year >= latestYear)
            .opacity(year >= latestYear ? 0.35 : 1)
            .accessibilityLabel("下一年")
        }
    }

    private var monthGrid: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
            spacing: 10
        ) {
            ForEach(1...12, id: \.self) { month in
                monthButton(month)
            }
        }
    }

    private var dayCalendar: some View {
        VStack(spacing: 8) {
            Text(dayTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            DatePicker(
                "选择日期",
                selection: $selectedDate,
                in: earliestDay...latestDay,
                displayedComponents: .date
            )
            .datePickerStyle(.graphical)
            .labelsHidden()
            .tint(Brand.accentControl)
            .environment(\.timeZone, calendar.timeZone)
            .environment(\.calendar, calendar)
        }
    }

    private var dayTitle: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: selectedDate)
    }

    private func monthButton(_ month: Int) -> some View {
        let date = calendar.date(from: DateComponents(year: year, month: month)) ?? store.selectedMonth
        let selected = store.calendarMode == .month
            && calendar.isDate(date, equalTo: store.selectedMonth, toGranularity: .month)
        let future = Self.startOfMonth(date) > latestMonth

        return Button {
            isPresented = false
            Task { await store.select(month: date) }
        } label: {
            Text("\(month)月")
                .font(.callout.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? Brand.onAccent : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(
                    selected ? Brand.accent : Color.primary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
        }
        .buttonStyle(.momRowPress)
        .disabled(future)
        .opacity(future ? 0.3 : 1)
    }

    private func changeYear(_ delta: Int) {
        let target = year + delta
        guard target >= earliestYear, target <= latestYear else { return }
        year = target
    }

    private static func startOfMonth(_ date: Date) -> Date {
        var value = Calendar(identifier: .gregorian)
        value.locale = Locale(identifier: "zh_CN")
        value.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return value.date(from: value.dateComponents([.year, .month], from: date)) ?? date
    }
}

// MARK: - 图片统一圆角

private enum OneImageStyle {
    /// One 模块所有矩形图片共用同一圆角，避免封面、正文、剧集、评论各不相同。
    static let corner: CGFloat = 14
}

// MARK: - 卡片

private struct OneArticleCard: View {
    @ObservedObject var store: OneStore
    let article: OneArticle
    var zoomID: String? = nil
    var zoomNamespace: Namespace.ID? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            OneVideoCover(
                urls: store.imageURLs(for: article),
                duration: article.videoLength,
                zoomID: zoomID,
                zoomNamespace: zoomNamespace
            )

            VStack(alignment: .leading, spacing: 6) {
                    Text(article.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 4) {
                        // 封面下只保留作者，不显示“国产/欧美”这类分类标签。
                        // 标题和作者同名时只显示一次，避免信息重复。
                        if !article.displayAuthor.isEmpty, normalizedAuthor != normalizedTitle {
                            Text(article.displayAuthor)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                        if !shortDate.isEmpty {
                            Text(shortDate)
                                .lineLimit(1)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(TextColor.secondary)

                    HStack(spacing: 8) {
                        OneStat(symbol: "eye", text: store.countText(article.views))
                        OneStat(symbol: "heart", text: store.countText(article.likeNumber))
                        if let replies = article.replyCounts, replies > 0 {
                            OneStat(symbol: "bubble.left", text: store.countText(replies))
                        }
                        Spacer(minLength: 0)
                    }
            }
            .padding(.horizontal, 2)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var shortDate: String {
        let day = article.publishedDay
        guard day.count >= 10 else { return "" }
        return String(day.dropFirst(5)).replacingOccurrences(of: "-", with: ".")
    }

    private var normalizedAuthor: String {
        article.displayAuthor.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var normalizedTitle: String {
        article.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// 视频封面永远 16:9，和文图的自然比例状态完全隔离，切换内容类型时不会复用旧比例。
private struct OneVideoCover: View {
    let urls: [URL]
    let duration: String?
    var zoomID: String? = nil
    var zoomNamespace: Namespace.ID? = nil

    var body: some View {
        if let zoomID, let zoomNamespace {
            coverBase
                .momZoomSource(id: zoomID, in: zoomNamespace, cornerRadius: OneImageStyle.corner)
        } else {
            coverBase
        }
    }

    private var coverBase: some View {
        Color.clear
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                OneRemoteImage(urls: urls)
                    .clipShape(
                        RoundedRectangle(cornerRadius: OneImageStyle.corner, style: .continuous)
                    )
                    .overlay(alignment: .bottomTrailing) {
                        HStack(spacing: 3) {
                            Image(systemName: "play.fill")
                                .font(.caption2.weight(.bold))
                            if let duration, !duration.isEmpty {
                                Text(duration)
                            }
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.52), in: Capsule())
                        .padding(7)
                    }
            }
    }
}

private struct OneStat: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
            Text(text)
        }
        .font(.caption2)
        .foregroundStyle(TextColor.secondary)
    }
}

// MARK: - 详情

/// 详情页背景：直接取当前封面的高斯模糊，不再使用与内容无关的动态背景。
private struct OneBlurredCoverBackground: View {
    let urls: [URL]
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                if let image, !privacyMode {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .scaleEffect(1.18)
                        .blur(radius: 34)
                }
                LinearGradient(
                    colors: [.black.opacity(0.30), .black.opacity(0.72), .black.opacity(0.88)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .task(id: urls) {
            image = await OneImageLoader.shared.image(for: urls)
        }
    }
}

private struct OneNativeSwipeBackEnabler: UIViewControllerRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        OneNativeSwipeBackController(coordinator: context.coordinator)
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var navigation: UINavigationController?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let navigation else { return false }
            // 推入/返回转场进行中不再次触发，避免连击导致一次多退一层。
            return navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil
        }
    }

    private final class OneNativeSwipeBackController: UIViewController {
        weak var coordinator: Coordinator?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            enableNativePop()
        }

        private func enableNativePop() {
            let navigation = navigationController
                ?? view.window?.rootViewController.flatMap { Self.findNavigation(in: $0) }
            guard let navigation else { return }
            coordinator?.navigation = navigation
            navigation.interactivePopGestureRecognizer?.delegate = coordinator
            navigation.interactivePopGestureRecognizer?.isEnabled = true
        }

        private static func findNavigation(in controller: UIViewController?) -> UINavigationController? {
            guard let controller else { return nil }
            if let navigation = controller as? UINavigationController { return navigation }
            if let tab = controller as? UITabBarController,
               let selected = tab.selectedViewController,
               let navigation = findNavigation(in: selected) {
                return navigation
            }
            for child in controller.children {
                if let navigation = findNavigation(in: child) { return navigation }
            }
            return controller.navigationController
        }
    }
}

private struct OneDetailView: View {
    @ObservedObject var store: OneStore
    let seed: OneArticle
    @Namespace private var zoomNamespace


    @State private var article: OneArticle
    @State private var playFullscreen = false
    @State private var showComments = false
    @State private var showSeries = false
    @State private var liked = false
    @State private var hasPlayed = false
    @State private var resumeTime: Double = 0
    @State private var toast: String?
    @State private var isDownloading = false
    @State private var selectedLine: Int?
    @State private var lineLatencies: [Int: Int] = [:]
    @State private var isTestingLines = false
    @State private var tagLayoutWidth: CGFloat = 0
    @State private var showCollection = false
    @State private var isPreparingPlayback = false
    @State private var preparedPlayback: OnePreparedPlayback?

    init(store: OneStore, seed: OneArticle) {
        self.store = store
        self.seed = seed
        _article = State(initialValue: seed)
    }

    private var playbackPlan: OnePlaybackPlan {
        store.playbackPlan(for: article, lineIndex: effectiveLine)
    }

    private var selectedVideoURL: URL? {
        playbackPlan.preferredMP4
    }

    private var hasVideo: Bool {
        playbackPlan.hasSource
    }

    private var bestLine: Int? {
        lineLatencies.min(by: { $0.value < $1.value })?.key
    }

    private var effectiveLine: Int? {
        selectedLine ?? bestLine
    }

    private func openPlayer() {
        guard hasVideo, !isPreparingPlayback else {
            if !hasVideo {
                toast = "这条内容没有视频"
                OneRuntimeLog.write("播放点击：无视频 article=\(article.id) video=\(article.videoFile ?? "") hls=\(article.videoHls ?? "")")
            }
            return
        }
        OneRuntimeLog.write("播放点击：article=\(article.id) mp4=\(playbackPlan.mp4URLs.count) hls=\(playbackPlan.hlsURLs.count)")
        // 详情页不再做首帧预检。预检依赖 AVPlayerItemVideoOutput，
        // HLS/部分 MP4 在真机上明明能起播也会被判成超时，用户点一次停在详情页。
        // 这里直接打开播放器，由播放器自己起播、失败后按候选源换源。
        preparedPlayback = nil
        playFullscreen = true
    }

    var body: some View {
        ZStack(alignment: .top) {
            OneBlurredCoverBackground(urls: store.imageURLs(for: article))
                .ignoresSafeArea()

            GeometryReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.lg) {
                        if hasVideo {
                            topUtilityRow
                        }
                        mediaHeader
                        metaBlock
                        if hasVideo {
                            playbackActions
                        }
                        tagBlock
                        seriesBlock
                        collectionBlock
                        GlassCard(radius: Radius.card, padding: Space.md) {
                            commentsPreview
                        }
                    }
                    // 详情页统一 16pt 左右边距；显式宽度避免不同页面被 ScrollView 拉成满宽。
                    .frame(width: max(proxy.size.width - Space.md * 2, 0), alignment: .leading)
                    .padding(.horizontal, Space.md)
                    .padding(.bottom, Space.xxl)
                }
            }

        }
        .navigationTitle(article.displayTitle.isEmpty ? "ONE" : article.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .sheet(isPresented: $showCollection) {
            OneCollectionSheet(
                store: store,
                current: article,
                articles: collectionArticles
            )
        }
        .task {
            // 合集、剧集、评论与详情并发；合集缓存每拉到一页立即发布，进入详情页不再空等。
            store.prefetchDetailDependencies(seed: seed)
            async let detailTask = store.detail(for: seed)
            async let commentsTask: Void = store.loadComments(articleId: seed.id)
            if let id = seed.seriesId, id > 0 {
                Task { await store.loadSeries(id: id) }
            }
            let updated = await detailTask
            article = updated
            if hasVideo { Task { await testLines() } }
            if let id = updated.seriesId, id > 0, id != seed.seriesId {
                Task { await store.loadSeries(id: id) }
            }
            await commentsTask
        }
        .momZoomNavigation(isPresented: $playFullscreen) {
            OnePlayerView(
                plan: playbackPlan,
                autoplay: true,
                showsCloseButton: true,
                // 先走 MP4 直链，避免为了 HLS 起本地回环网关而弹本地网络权限。
                preferHLS: false,
                prepared: preparedPlayback,
                resumeAt: resumeTime,
                onProgress: { seconds in
                    guard seconds.isFinite, seconds >= 0 else { return }
                    resumeTime = seconds
                    if seconds > 1 {
                        hasPlayed = true
                    } else if !playFullscreen {
                        hasPlayed = false
                    }
                },
                onFinished: {
                    resumeTime = 0
                    hasPlayed = false
                }
            )
            .environment(\.locale, Locale(identifier: "zh-Hans"))
            .momZoomDestination(id: "one-player", in: zoomNamespace)
            .momZoomFullScreenChrome()
        }
        .onChange(of: playFullscreen) { isPresented in
            guard !isPresented else { return }
            preparedPlayback = nil
            if resumeTime > 1 { hasPlayed = true }
        }
        .sheet(isPresented: $showComments) {
            OneCommentsSheet(store: store, article: article)
        }
        .sheet(isPresented: $showSeries) {
            OneSeriesSheet(store: store)
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, Space.md)
                    .padding(.vertical, Space.xs)
                    .background(.black.opacity(0.72), in: Capsule())
                    .padding(.bottom, Space.lg)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.toast, value: toast)
        // 高斯模糊封面是深色底，固定深色语义环境，避免浅色模式黑字落在暗底上。
        // RootShell 在根节点注入 colorScheme，只有 environment 能覆盖它。
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
    }

    // MARK: 图 1：16:9 视频头图 + 播放键

    private var mediaHeader: some View {
        ZStack {
            if !article.coverCandidates.isEmpty {
                OneRemoteImage(urls: store.imageURLs(for: article))
                    .frame(maxWidth: .infinity)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
            } else {
                Rectangle()
                    .fill(.black.opacity(0.72))
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
            }

            if let length = article.videoLength, !length.isEmpty {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(length)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(Space.sm)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: OneImageStyle.corner, style: .continuous))
    }

    /// 线路与测速放在详情右上角；封面在其下方，间隔 20pt，避免与封面重叠。
    private var topUtilityRow: some View {
        HStack {
            Spacer(minLength: 0)
            lineSpeedGroup
                .frame(width: 112)
        }
        .padding(.top, Space.xs)
    }

    // MARK: 标题 / 作者 / 统计

    private var metaBlock: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(article.displayTitle)
                .font(.title2.weight(.bold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if let rawLength = article.videoLength?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawLength.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.caption2.weight(.semibold))
                    Text("时长 \(rawLength)")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(TextColor.secondary)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("时长 \(rawLength)")
            }

            HStack(spacing: 6) {
                if !article.publishedDay.isEmpty {
                    Text(article.publishedDay)
                }
                if !article.displayAuthor.isEmpty {
                    Text("·")
                    Text(article.displayAuthor)
                }
                Text("·")
                Image(systemName: "heart.fill")
                    .font(.caption2)
                Text(store.countText(article.likeNumber))
            }
            .font(.caption)
            .foregroundStyle(TextColor.secondary)
            .lineLimit(1)

            HStack(spacing: 6) {
                Text("\(store.countText(article.views)) 次观看")
                Text("·")
                Text("收藏 \(store.countText(article.collectionNumber))")
                Text("·")
                Text("评论 \(store.countText(article.replyCounts))")
            }
            .font(.caption)
            .foregroundStyle(TextColor.secondary)
        }
    }

    // MARK: 播放 + 喜欢 / 下载 + 线路 / 测速

    // MARK: 播放 / 喜欢+下载 / 线路+测速（同一行）

    private var playbackActions: some View {
        GeometryReader { proxy in
            let spacing = Space.xs
            let available = max(proxy.size.width - spacing, 0)
            HStack(spacing: spacing) {
                playButton
                    .frame(width: available * 2 / 3)
                likeDownloadGroup
                    .frame(width: available / 3)
            }
        }
        .frame(height: 48)
    }

    private var playButton: some View {
        Button {
            openPlayer()
        } label: {
            HStack(spacing: 4) {
                if isPreparingPlayback {
                    ProgressView()
                        .tint(Brand.onAccentControl)
                        .scaleEffect(0.8)
                } else {
                    Image(systemName: playButtonSymbol)
                }
                Text(playButtonTitle)
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(Brand.onAccentControl)
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 48)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .modifier(OneGlassCapsule(tint: Brand.accentControl))
        .momZoomCapsuleSource(id: "one-player", in: zoomNamespace, height: 48)
        .disabled(!hasVideo || isPreparingPlayback)
        .opacity(hasVideo ? 1 : 0.4)
    }

    private var playButtonTitle: String {
        if isPreparingPlayback { return "准备中…" }
        if playFullscreen { return "播放中" }
        if hasPlayed { return "继续播放 \(resumeClockText)" }
        return hasVideo ? "播放" : "无视频"
    }

    /// 继续播放时显示当前进度，保持在一行内。
    private var resumeClockText: String {
        let total = max(0, Int(resumeTime.rounded(.down)))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    private var playButtonSymbol: String {
        if playFullscreen { return "waveform" }
        if hasPlayed { return "arrow.clockwise" }
        return hasVideo ? "play.fill" : "video.slash"
    }

    /// 喜欢与下载视觉上合并为一个胶囊，但两个图标各自直接响应点击。
    private var likeDownloadGroup: some View {
        HStack(spacing: 0) {
            Button {
                liked.toggle()
                OneHaptics.press()
            } label: {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .momScaledFont(17, weight: .semibold)
                    .foregroundStyle(liked ? Brand.accentHighlight : Color.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.momRowPress)
            .accessibilityLabel(liked ? "取消喜欢" : "喜欢")

            Rectangle()
                .fill(Color.primary.opacity(0.18))
                .frame(width: 1, height: 20)

            Button {
                downloadVideo()
            } label: {
                Image(systemName: "arrow.down")
                    .momScaledFont(16, weight: .semibold)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.momRowPress)
            .disabled(selectedVideoURL == nil || isDownloading)
            .opacity(selectedVideoURL == nil || isDownloading ? 0.4 : 1)
            .accessibilityLabel("下载视频")
        }
        .frame(maxWidth: .infinity)
        .modifier(OneGlassCapsule())
    }

    /// 线路与测速视觉上合并为一个胶囊：线路图标单独弹线路列表，测速图标直接测速。
    private var lineSpeedGroup: some View {
        HStack(spacing: 0) {
            Menu {
                Button {
                    selectedLine = nil
                } label: {
                    HStack {
                        Text("自动（推荐）")
                        if selectedLine == nil {
                            Image(systemName: "checkmark")
                        }
                    }
                }

                ForEach(store.lineHosts.indices, id: \.self) { index in
                    Button {
                        selectedLine = index
                    } label: {
                        HStack {
                            Text("线路 \(index + 1) · \(latencyText(index))")
                            if selectedLine == index {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: isTestingLines ? "hourglass" : "arrow.triangle.branch")
                    .momScaledFont(17, weight: .semibold)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.momRowPress)
            .accessibilityLabel("线路")

            Rectangle()
                .fill(Color.primary.opacity(0.18))
                .frame(width: 1, height: 20)

            Button {
                Task { await testLines() }
            } label: {
                Image(systemName: "speedometer")
                    .momScaledFont(17, weight: .semibold)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.momRowPress)
            .disabled(isTestingLines || store.lineHosts.isEmpty)
            .opacity(isTestingLines || store.lineHosts.isEmpty ? 0.4 : 1)
            .accessibilityLabel("测速")
        }
        .frame(maxWidth: .infinity)
        .modifier(OneGlassCapsule())
    }

    private func latencyText(_ index: Int) -> String {
        guard let ms = lineLatencies[index] else { return "不通" }
        return "\(ms) ms"
    }

    private func testLines() async {
        guard !isTestingLines else { return }
        let plans = store.lineHosts.indices.map { index -> (Int, URL?, [String: String]) in
            let plan = store.playbackPlan(for: article, lineIndex: index)
            return (index, plan.preferredMP4, plan.headers)
        }
        guard !plans.isEmpty else { return }
        await MainActor.run { isTestingLines = true }
        var results: [Int: Int] = [:]
        await withTaskGroup(of: (Int, Int?).self) { group in
            for (index, url, headers) in plans {
                group.addTask {
                    (index, await Self.measure(url, headers: headers))
                }
            }
            for await (index, value) in group {
                if let value { results[index] = value }
            }
        }
        await MainActor.run {
            lineLatencies = results
            isTestingLines = false
            OneRuntimeLog.write("线路测速：\(results.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)ms" }.joined(separator: " "))")
        }
    }

    /// 测真实媒体地址，而不是只测线路根路径。根路径 200 但视频路径 404
    /// 的线路会被排除，避免点播放后先等这条线路超时。
    private static func measure(_ url: URL?, headers: [String: String]) async -> Int? {
        guard let url else { return nil }
        return await OneSourceProbe.latency(for: url, headers: headers, timeout: 2.5)
    }

    // MARK: 标签

    private var tagRows: [[String]] {
        let tags = Array(article.allTags.prefix(8))
        guard !tags.isEmpty else { return [] }
        // 首帧 preference 还没回传时也要按页面宽度换行，否则会先渲染成一行。
        let availableWidth = tagLayoutWidth > 1
            ? tagLayoutWidth
            : max(UIScreen.main.bounds.width - Space.md * 2, 200)

        let font = UIFont.systemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize,
            weight: .medium
        )
        var rows: [[String]] = []
        var row: [String] = []
        var x: CGFloat = 0

        for tag in tags {
            let textWidth = (tag as NSString).size(withAttributes: [.font: font]).width
            let chipWidth = textWidth + 24
            if !row.isEmpty, x + chipWidth > availableWidth {
                rows.append(row)
                if rows.count == 2 { break }
                row = []
                x = 0
            }
            row.append(tag)
            x += chipWidth + 6
        }
        if rows.count < 2, !row.isEmpty {
            rows.append(row)
        }
        return Array(rows.prefix(2))
    }

    private var tagBlock: some View {
        Group {
            if !article.allTags.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(tagRows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 6) {
                            ForEach(row, id: \.self) { tag in
                                tagChip(tag)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: OneTagLayoutWidthKey.self, value: proxy.size.width)
                    }
                )
                .onPreferenceChange(OneTagLayoutWidthKey.self) { width in
                    if width > 1, abs(width - tagLayoutWidth) > 0.5 {
                        tagLayoutWidth = width
                    }
                }
            }
        }
    }

    private func tagChip(_ tag: String) -> some View {
        Text(tag)
            .font(.caption.weight(.medium))
            .foregroundStyle(TextColor.secondary)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
            .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: 剧集

    private var seriesBlock: some View {
        Group {
            if article.seriesId != nil, let detail = store.seriesDetail, let chapters = detail.chapters, !chapters.isEmpty {
                VStack(alignment: .leading, spacing: Space.sm) {
                    HStack {
                        Text("剧集")
                            .font(.headline)
                        Text("\(chapters.count) 话")
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                        Spacer()
                        Button("全部") { showSeries = true }
                            .font(.footnote.weight(.semibold))
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Space.sm) {
                            ForEach(chapters.prefix(12)) { chapter in
                                VStack(alignment: .leading, spacing: 4) {
                                    if let path = chapter.thumbnail ?? chapter.thumb {
                                        OneRemoteImage(urls: store.imageURLs(path))
                                            .frame(width: 116, height: 78)
                                            .clipShape(RoundedRectangle(cornerRadius: OneImageStyle.corner, style: .continuous))
                                    }
                                    Text("第 \(chapter.chapter ?? 0) 话")
                                        .font(.caption2)
                                        .foregroundStyle(TextColor.secondary)
                                }
                                .frame(width: 116, alignment: .leading)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: 评论预览

    private var collectionSource: [OneArticle] {
        // 合集只使用全时间线搜索结果；点按条目时已开始预取，store 每拉到一页即发布刷新。
        store.collectionCache[store.collectionKey(for: seed.displayTitle)] ?? []
    }

    private var collectionArticles: [OneArticle] {
        guard !collectionSource.isEmpty else { return [] }
        return collectionSource.filter { item in
            item.id != article.id &&
            Self.titleSimilarity(article.displayTitle, item.displayTitle) >= 0.30
        }
    }

    private var collectionTitle: String {
        let titles = [article.displayTitle] + collectionArticles.map(\.displayTitle)
        guard var prefix = titles.first else { return article.displayTitle }
        for title in titles.dropFirst() {
            prefix = String(prefix.commonPrefix(with: title))
            if prefix.count < 4 { break }
        }
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return trimmed.count >= 4 ? trimmed : article.displayTitle
    }

    private var collectionBlock: some View {
        Group {
            if !collectionArticles.isEmpty {
                VStack(alignment: .leading, spacing: Space.sm) {
                    HStack(spacing: 6) {
                        Text("合集")
                            .font(.headline)
                        Text("\(collectionArticles.count + 1) 部")
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                        Spacer(minLength: 0)
                        Button("全部") { showCollection = true }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                    }
                    Text(collectionTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    ForEach(Array(collectionArticles.prefix(6))) { item in
                        NavigationLink {
                            OneDetailView(store: store, seed: item)
                                .momZoomDestination(id: "one-col-\(item.id)", in: zoomNamespace)
                        } label: {
                            HStack(alignment: .top, spacing: Space.sm) {
                                OneRemoteImage(urls: store.imageURLs(for: item))
                                    .frame(width: 128, height: 72)
                                    .clipShape(
                                        RoundedRectangle(
                                            cornerRadius: OneImageStyle.corner,
                                            style: .continuous
                                        )
                                    )
                                    .momZoomSource(id: "one-col-\(item.id)", in: zoomNamespace, cornerRadius: OneImageStyle.corner)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.displayTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Text(collectionSummary(item))
                                        .font(.caption)
                                        .foregroundStyle(TextColor.secondary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }

                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(TextColor.secondary)
                                    .padding(.top, 4)
                            }
                            .padding(8)
                            .background(
                                Color.primary.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                            )
                        }
                        .buttonStyle(PressableStyle())
                        .simultaneousGesture(TapGesture().onEnded {
                            store.prefetchDetailDependencies(seed: item)
                        })
                    }

                    if collectionArticles.count > 6 {
                        Text("还有 \(collectionArticles.count - 6) 部")
                            .font(.caption)
                            .foregroundStyle(TextColor.secondary)
                    }
                }
            }
        }
    }

    private func collectionSummary(_ item: OneArticle) -> String {
        (item.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizedTitle(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func titleSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let a = Array(normalizedTitle(lhs))
        let b = Array(normalizedTitle(rhs))
        if a.isEmpty || b.isEmpty { return a.isEmpty && b.isEmpty ? 1 : 0 }
        if a == b { return 1 }

        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current.append(min(
                    previous[j] + 1,
                    min(current[j - 1] + 1, previous[j - 1] + cost)
                ))
            }
            previous = current
        }
        let distance = previous[b.count]
        return 1 - Double(distance) / Double(max(a.count, b.count))
    }

    private var commentsPreview: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack {
                Text("评论")
                    .font(.headline)
                Text(store.countText(article.replyCounts))
                    .font(.caption)
                    .foregroundStyle(TextColor.secondary)
                Spacer()
                Button("全部") { showComments = true }
                    .font(.footnote.weight(.semibold))
            }

            if store.commentsLoading, store.comments.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Space.sm)
            } else if store.comments.isEmpty {
                Text("还没有可见评论")
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
            } else {
                ForEach(store.comments.prefix(4)) { comment in
                    OneCommentRow(store: store, comment: comment)
                }
            }
        }
    }

    // MARK: 下载

    private func downloadVideo() {
        guard !isDownloading, let url = selectedVideoURL else { return }
        isDownloading = true
        let headers = playbackPlan.headers
        let title = (article.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let destination = try await GoSpeedDownloadCenter.shared.download(
                    url: url,
                    headers: headers,
                    fileName: title.isEmpty ? nil : title,
                    tag: "one"
                )
                await MainActor.run {
                    isDownloading = false
                    showToast("已下载到本地下载文件夹：\(destination.lastPathComponent)")
                }
            } catch {
                await MainActor.run {
                    isDownloading = false
                    showToast(error.localizedDescription)
                }
            }
        }
    }

    private func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            if toast == text { toast = nil }
        }
    }
}

// MARK: - 评论

private struct OneCommentRow: View {
    @ObservedObject var store: OneStore
    let comment: OneComment

    @Namespace private var zoomNamespace
    @State private var expanded = false
    @State private var canExpand = false

    private var avatarPath: String? {
        for candidate in [comment.avatarThumbnail, comment.avatar] {
            let value = (candidate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        return nil
    }

    private var imagePaths: [String] {
        var result: [String] = []
        for image in comment.images ?? [] {
            for candidate in [image.imageSmallPath, image.imagePath, image.imageBigPath] {
                if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                    if !result.contains(value) { result.append(value) }
                    break
                }
            }
        }
        if result.isEmpty {
            for candidate in [comment.imagePath] {
                if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                    result.append(value)
                }
            }
        }
        return result
    }

    var body: some View {
        HStack(alignment: .top, spacing: Space.sm) {
            if let path = avatarPath {
                OneRemoteImage(urls: store.imageURLs(path))
                    .frame(width: 36, height: 36)
                    .clipShape(Circle())
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .font(.title2)
                    .foregroundStyle(TextColor.secondary.opacity(0.55))
                    .frame(width: 36, height: 36)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(comment.displayAuthor)
                        .font(.caption.weight(.semibold))
                    if let date = comment.createdAt, !date.isEmpty {
                        Text(String(date.prefix(10)))
                            .font(.caption2)
                            .foregroundStyle(TextColor.secondary)
                    }
                    if let count = comment.replyCount, count > 0 {
                        Text("· \(count) 回复")
                            .font(.caption2)
                            .foregroundStyle(TextColor.secondary)
                    }
                    Spacer(minLength: 0)
                }

                if !comment.displayText.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(comment.displayText)
                            .font(.footnote)
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(expanded ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                            .background(
                                GeometryReader { proxy in
                                    Color.clear.preference(
                                        key: OneCommentTextWidthKey.self,
                                        value: proxy.size.width
                                    )
                                }
                            )
                            .onPreferenceChange(OneCommentTextWidthKey.self) { width in
                                updateExpansion(width: width)
                            }

                        if canExpand {
                            Button(expanded ? "收起" : "展开全文") {
                                withAnimation(Motion.standard) {
                                    expanded.toggle()
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Brand.accentText)
                            .buttonStyle(.momRowPress)
                        }
                    }
                }

                if !imagePaths.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(imagePaths.prefix(3).enumerated()), id: \.offset) { offset, path in
                            let zoomID = commentImageZoomID(offset)
                            NavigationLink {
                                OneCommentImageViewer(
                                    previews: imagePaths.map {
                                        OneCommentImagePreview(urls: store.imageURLs($0))
                                    },
                                    initialIndex: offset
                                )
                                .momZoomDestination(id: zoomID, in: zoomNamespace)
                                .momZoomFullScreenChrome()
                            } label: {
                                OneRemoteImage(
                                    urls: store.imageURLs(path),
                                    showsPlaceholder: false
                                )
                                .frame(width: 92, height: 92)
                                .clipShape(RoundedRectangle(cornerRadius: OneImageStyle.corner, style: .continuous))
                                .momZoomSource(id: zoomID, in: zoomNamespace, cornerRadius: OneImageStyle.corner)
                            }
                            .buttonStyle(.momRowPress)
                            .accessibilityLabel("查看评论图片")
                        }
                    }
                }

                if let likes = comment.likes, likes > 0 {
                    Label("\(likes)", systemImage: "heart")
                        .font(.caption2)
                        .foregroundStyle(TextColor.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func commentImageZoomID(_ offset: Int) -> String {
        "one-comment-\(comment.id)-\(offset)"
    }

    private func updateExpansion(width: CGFloat) {
        guard width > 0, !comment.displayText.isEmpty else {
            canExpand = false
            return
        }
        let font = UIFont.preferredFont(forTextStyle: .footnote)
        let rect = (comment.displayText as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        canExpand = rect.height > font.lineHeight * 2.08
    }
}

private struct OneCommentTextWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct OneTagLayoutWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct OneCommentImagePreview: Identifiable {
    let id = UUID()
    let urls: [URL]
}

 /// 评论图片查看器：原生液态玻璃底、分享、左右切图、下滑关闭、双指缩放。
private struct OneCommentImageViewer: View {
    let previews: [OneCommentImagePreview]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var index: Int
    @State private var slideDirection: Int = 1
    @State private var showShare = false

    init(previews: [OneCommentImagePreview], initialIndex: Int) {
        self.previews = previews
        let upper = max(previews.count - 1, 0)
        _index = State(initialValue: min(max(initialIndex, 0), upper))
    }

    private var currentURL: URL? {
        guard previews.indices.contains(index) else { return nil }
        return previews[index].urls.first
    }

    var body: some View {
        ZStack {
            OneImageViewerGlassBackground()
                .ignoresSafeArea()

            if previews.indices.contains(index) {
                OneGlassImageViewerPage(
                    urls: previews[index].urls,
                    resetToken: index,
                    onDismiss: { dismiss() },
                    onPage: step
                )
                .id(index)
                .transition(imageTransition)
                .padding(.horizontal, Space.xs)
                .padding(.vertical, 56)
            }

            VStack {
                HStack {
                    Spacer()
                    Button {
                        showShare = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .momScaledFont(17, weight: .semibold)
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .modifier(OneGlassCircle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("分享图片")
                }
                .padding(.horizontal, Space.md)
                .padding(.top, Space.sm)

                Spacer()

                if previews.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(previews.indices, id: \.self) { i in
                            Circle()
                                .fill(i == index ? Color.primary : Color.primary.opacity(0.35))
                                .frame(width: i == index ? 7 : 6, height: i == index ? 7 : 6)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .modifier(OneGlassCapsule())
                    .padding(.bottom, Space.md)
                }
            }
        }
        .sheet(isPresented: $showShare) {
            OneGlassShareSheet(items: currentURL.map { [$0] } ?? [])
        }
    }

    private var imageTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let insertion: Edge = slideDirection > 0 ? .trailing : .leading
        let removal: Edge = slideDirection > 0 ? .leading : .trailing
        return .asymmetric(
            insertion: .move(edge: insertion).combined(with: .opacity).combined(with: .scale(scale: 0.96)),
            removal: .move(edge: removal).combined(with: .opacity).combined(with: .scale(scale: 0.96))
        )
    }

    private func step(_ delta: Int) {
        let next = min(max(index + delta, 0), max(previews.count - 1, 0))
        guard next != index else { return }
        slideDirection = next > index ? 1 : -1
        withAnimation(reduceMotion ? Animation.spring(response: 0.2, dampingFraction: 1) : Motion.imageRatio) {
            index = next
        }
    }
}

private struct OneImageViewerGlassBackground: View {
    var body: some View {
        if #available(iOS 26.0, *) {
            Rectangle()
                .fill(Color.clear)
                .glassEffect(.regular, in: Rectangle())
        } else {
            Rectangle()
                .fill(.ultraThinMaterial)
        }
    }
}

private struct OneGlassImageViewerPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let urls: [URL]
    let resetToken: Int
    let onDismiss: () -> Void
    let onPage: (Int) -> Void

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var dragTranslation: CGSize = .zero

    var body: some View {
        GeometryReader { proxy in
            OneRemoteImage(urls: urls, contentMode: .fit, showsPlaceholder: false)
                .frame(width: proxy.size.width, height: proxy.size.height)
                .scaleEffect(scale)
                .offset(
                    x: offset.width + dragTranslation.width,
                    y: offset.height + dragTranslation.height
                )
                .contentShape(Rectangle())
                .gesture(dragGesture)
                .simultaneousGesture(magnificationGesture)
                .onTapGesture(count: 2) {
                    withAnimation(reduceMotion ? nil : Motion.imageRatio) {
                        if scale > 1.01 {
                            scale = 1
                            offset = .zero
                        } else {
                            scale = 2.4
                        }
                        lastScale = scale
                        lastOffset = offset
                    }
                }
        }
        .onChange(of: resetToken) { _ in
            resetZoom()
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if scale > 1.01 {
                    offset = CGSize(
                        width: lastOffset.width + value.translation.width,
                        height: lastOffset.height + value.translation.height
                    )
                } else {
                    dragTranslation = value.translation
                }
            }
            .onEnded { value in
                if scale > 1.01 {
                    lastOffset = offset
                    return
                }

                let dx = value.translation.width
                let dy = value.translation.height
                if abs(dy) > abs(dx) * 1.15, dy > 100 {
                    onDismiss()
                } else if abs(dx) > 60, abs(dx) > abs(dy) {
                    onPage(dx < 0 ? 1 : -1)
                }
                withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.86)) {
                    dragTranslation = .zero
                }
            }
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(max(lastScale * value, 1), 4)
            }
            .onEnded { _ in
                if scale <= 1.01 {
                    scale = 1
                    offset = .zero
                    lastOffset = .zero
                }
                lastScale = scale
            }
    }

    private func resetZoom() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
        dragTranslation = .zero
    }
}

private struct OneGlassShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// 合集完整列表：半屏 sheet，可上拉到 large。
private struct OneCollectionSheet: View {
    @ObservedObject var store: OneStore
    let current: OneArticle
    let articles: [OneArticle]

    @Environment(\.dismiss) private var dismiss
    @Namespace private var zoomNamespace


    private var items: [OneArticle] {
        [current] + articles
    }

    var body: some View {
        MOMNavigationStack {
            ScrollView {
                LazyVStack(spacing: Space.sm) {
                    ForEach(items) { item in
                        NavigationLink {
                            OneDetailView(store: store, seed: item)
                                .momZoomDestination(id: "one-sheet-\(item.id)", in: zoomNamespace)
                        } label: {
                            HStack(alignment: .top, spacing: Space.sm) {
                                OneRemoteImage(urls: store.imageURLs(for: item))
                                    .frame(width: 112, height: 63)
                                    .clipShape(
                                        RoundedRectangle(
                                            cornerRadius: OneImageStyle.corner,
                                            style: .continuous
                                        )
                                    )
                                    .momZoomSource(id: "one-sheet-\(item.id)", in: zoomNamespace, cornerRadius: OneImageStyle.corner)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.displayTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Text(item.displayAuthor)
                                        .font(.caption)
                                        .foregroundStyle(TextColor.secondary)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(TextColor.secondary)
                                    .padding(.top, 4)
                            }
                            .padding(8)
                            .background(
                                Color.primary.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                            )
                        }
                        .buttonStyle(PressableStyle())
                        .simultaneousGesture(TapGesture().onEnded {
                            store.prefetchDetailDependencies(seed: item)
                        })
                    }
                }
                .padding(Space.md)
            }
            .navigationTitle("合集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .modifier(OneExpandableHalfSheet())
    }
}

private struct OneCommentsSheet: View {
    @ObservedObject var store: OneStore
    let article: OneArticle
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MOMNavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.md) {
                    if store.comments.isEmpty, !store.commentsLoading {
                        Text("还没有可见评论")
                            .font(.footnote)
                            .foregroundStyle(TextColor.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, Space.xxl)
                    } else {
                        ForEach(store.comments) { comment in
                            OneCommentRow(store: store, comment: comment)
                                .task { await store.loadMoreComments(articleId: article.id) }
                        }
                    }
                    if store.commentsLoading {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                .padding(Space.margin)
            }
            .navigationTitle("评论 \(store.countText(article.replyCounts))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

private struct OneSeriesSheet: View {
    @ObservedObject var store: OneStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MOMNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.sm) {
                    if let detail = store.seriesDetail {
                        if let title = detail.title {
                            Text(title).font(.title3.weight(.semibold))
                        }
                        ForEach(detail.chapters ?? []) { chapter in
                            HStack(spacing: Space.sm) {
                                Text("\(chapter.chapter ?? 0)")
                                    .font(.caption.weight(.semibold))
                                    .frame(width: 28)
                                Text(chapter.title ?? "第 \(chapter.chapter ?? 0) 话")
                                    .font(.footnote)
                                    .lineLimit(2)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 6)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, Space.xxl)
                    }
                }
                .padding(Space.margin)
            }
            .navigationTitle("剧集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct OneActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private enum OneHaptics {
    static func press() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred(intensity: 0.7)
    }
}

// MARK: - 详情表面

private struct OneGlassCircle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        }
    }
}

private struct OneGlassCapsule: ViewModifier {
    var tint: Color? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                content.glassEffect(.regular.tint(tint).interactive(), in: Capsule())
            } else {
                content.glassEffect(.regular.interactive(), in: Capsule())
            }
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .background(tint?.opacity(0.85) ?? .clear, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        }
    }
}

private struct OneActionSurface: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
        }
    }
}

private struct OneSettingsSurface: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.background(.clear).glassEffect(.regular, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
    }
}

private struct OnePrimarySurface: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .foregroundStyle(Brand.onAccentControl)
                .modifier(OneGlassCapsule(tint: Brand.accentControl.opacity(0.92)))
        } else {
            content
                .foregroundStyle(Color.secondary)
                .background(Color.primary.opacity(0.08), in: Capsule())
        }
    }
}

// MARK: - 账号

/// 账号 Sheet 固定大尺寸：避免半屏 detent 中推入二级页时反复触发布局与高度动画造成卡顿。
private struct OneAccountSheetHost<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            content
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}

private struct OneAccountView: View {
    @ObservedObject var store: OneStore
    @Environment(\.dismiss) private var dismiss
    @State private var showLogin = false
    @State private var showRemoteConfig = false

    var body: some View {
        MOMNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    Text("当前账号")
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .padding(.horizontal, Space.xxs)

                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(spacing: 0) {
                            HStack(spacing: Space.sm) {
                                Text("会话")
                                    .font(.system(.callout))
                                    .foregroundStyle(TextColor.secondary)
                                Spacer(minLength: Space.xs)
                                Text("\(store.accountTitle)（\(store.accountSubtitle)）")
                                    .font(.system(.callout))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .frame(minHeight: 48)

                            divider

                            Button {
                                Task { await store.switchGuest() }
                            } label: {
                                HStack(spacing: Space.sm) {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                    Text("换一个新账号")
                                    Spacer(minLength: 0)
                                }
                                .font(.system(.callout))
                                .foregroundStyle(Brand.accentText)
                                .frame(minHeight: 48)
                            }
                            .buttonStyle(.momRowPress)
                            .disabled(store.isLoggingIn)

                            divider

                            Button {
                                showLogin = true
                            } label: {
                                HStack(spacing: Space.sm) {
                                    Image(systemName: "person.crop.circle.badge.key")
                                    Text("登录自己的账号")
                                    Spacer(minLength: 0)
                                }
                                .font(.system(.callout))
                                .foregroundStyle(Brand.accentText)
                                .frame(minHeight: 48)
                            }
                            .buttonStyle(.momRowPress)

                            if !store.isGuest {
                                divider
                                Button {
                                    Task { await store.logout() }
                                } label: {
                                    HStack(spacing: Space.sm) {
                                        Image(systemName: "rectangle.portrait.and.arrow.right")
                                        Text("退出登录")
                                        Spacer(minLength: 0)
                                    }
                                    .font(.system(.callout))
                                    .foregroundStyle(Brand.accentText)
                                    .frame(minHeight: 48)
                                }
                                .buttonStyle(.momRowPress)
                                .disabled(store.isLoggingIn)
                            }
                        }
                    }

                    Text("可以换一个新游客，或用自己的手机号 + 密码登录\n刷新不出来时，先换一个新账号，不行再换节点")
                        .font(.system(.caption))
                        .foregroundStyle(TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, Space.xxs)

                    Button {
                        showRemoteConfig = true
                    } label: {
                        HStack(spacing: Space.sm) {
                            Image(systemName: "network")
                                .foregroundStyle(Brand.accentText)
                            Text("接口与远程配置")
                                .font(.system(.callout))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, Space.md)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.momRowPress)
                    .modifier(OneSettingsSurface())
                    .accessibilityLabel("接口与远程配置")

                    if let message = store.loginMessage, !message.isEmpty {
                        Text(message)
                            .font(.system(.caption))
                            .foregroundStyle(TextColor.secondary)
                            .padding(.horizontal, Space.xxs)
                    }
                }
                .padding(Space.margin)
            }
            .momZoomNavigation(isPresented: $showRemoteConfig) {
                OneRemoteConfigView(store: store)
            }
            .navigationTitle("账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: $showLogin) {
            OneLoginSheet(store: store)
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(LineColor.hairline)
            .frame(height: 1)
    }
}

private struct OneStartupSpeedSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(OnePlaybackSettings.hlsEnabledKey) private var hlsPlayback = true
    @AppStorage(OnePlaybackSettings.showStartupDurationKey) private var showStartupDuration = false
    @AppStorage(OnePlaybackSettings.fastStartKey) private var fastStart = false

    var body: some View {
        MOMNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    Text("起播速度")
                        .font(.headline)
                        .foregroundStyle(.primary)

                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(spacing: 0) {
                            settingToggle(
                                title: "HLS 播放（起播更快）",
                                isOn: $hlsPlayback
                            )
                            divider
                            settingToggle(
                                title: "显示起播耗时",
                                isOn: $showStartupDuration
                            )
                            divider
                            settingToggle(
                                title: "快速起播（实验）",
                                isOn: $fastStart
                            )
                        }
                    }

                    Text("HLS 优先通过本地网关起播；快速起播会跳过部分探测，弱网下更明显。显示起播耗时会在播放器左上角显示本次起播耗时。")
                        .font(.system(.caption))
                        .foregroundStyle(TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Space.md)
            }
            .navigationTitle("起播速度")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .modifier(OneHalfSheet())
    }

    private func settingToggle(title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(.system(.callout))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tint(AppAccent.current.accent)
        .frame(minHeight: 48)
    }

    private var divider: some View {
        Rectangle()
            .fill(LineColor.hairline)
            .frame(height: 1)
    }
}

private struct OneLoginSheet: View {
    @ObservedObject var store: OneStore
    @Environment(\.dismiss) private var dismiss

    @State private var mobile = ""
    @State private var password = ""
    @State private var submitting = false

    var body: some View {
        MOMNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    HStack {
                        Button {
                            dismiss()
                        } label: {
                            Text("取消")
                                .font(.system(.callout))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, Space.md)
                                .frame(height: 38)
                                .modifier(OneChipSurface(selected: false, glass: false))
                        }
                        .buttonStyle(PressableStyle())

                        Spacer(minLength: 0)

                        Text("登录账号")
                            .font(.headline)
                            .foregroundStyle(.primary)

                        Spacer(minLength: 0)

                        Color.clear.frame(width: 62, height: 1)
                    }

                    GlassCard(radius: Radius.card, padding: Space.md) {
                        VStack(spacing: 0) {
                            loginRow("区号") {
                                Text("+ 86")
                                    .font(.system(.callout))
                                    .foregroundStyle(.primary)
                            }
                            divider
                            loginRow("手机号") {
                                TextField("手机号", text: $mobile)
                                    .keyboardType(.numberPad)
                                    .textContentType(.telephoneNumber)
                                    .multilineTextAlignment(.trailing)
                            }
                            divider
                            loginRow("密码") {
                                SecureField("密码", text: $password)
                                    .textContentType(.password)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    }

                    Text("只支持手机号 + 密码登录，不支持验证码登录和注册\n不登录也完全可以：默认就是随机游客账号\n密码不会保存，登录后拿到的凭证（token）存在系统钥匙串里")
                        .font(.system(.caption))
                        .foregroundStyle(TextColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let message = store.loginMessage, !message.isEmpty {
                        Text(message)
                            .font(.system(.caption))
                            .foregroundStyle(TextColor.secondary)
                    }

                    Button {
                        submitting = true
                        Task {
                            let ok = await store.login(mobile: mobile, password: password)
                            submitting = false
                            if ok { dismiss() }
                        }
                    } label: {
                        HStack {
                            Text(store.isLoggingIn || submitting ? "登录中…" : "登录")
                                .font(.callout.weight(.semibold))
                            if store.isLoggingIn || submitting { ProgressView() }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                    }
                    .buttonStyle(.momRowPress)
                    .modifier(OnePrimarySurface(enabled: canSubmit))
                    .disabled(!canSubmit)

                    Spacer(minLength: 0)
                }
                .padding(Space.margin)
            }
            .navigationBarHidden(true)
        }
        .navigationViewStyle(.stack)
    }

    private var canSubmit: Bool {
        !mobile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
            && !store.isLoggingIn
            && !submitting
    }

    private func loginRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: Space.sm) {
            Text(title)
                .font(.system(.callout))
                .foregroundStyle(.primary)
            Spacer(minLength: Space.xs)
            content()
                .font(.system(.callout))
                .foregroundStyle(.primary)
        }
        .frame(minHeight: 48)
    }

    private var divider: some View {
        Rectangle()
            .fill(LineColor.hairline)
            .frame(height: 1)
    }
}

private struct OneRemoteConfigView: View {
    @ObservedObject var store: OneStore
    @Environment(\.dismiss) private var dismiss
    @State private var showURLAlert = false
    @State private var draftURL = ""
    @State private var gatewayReady = false
    @State private var gatewayLabel = "未启动"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.md) {
                Text("接口与远程配置")
                    .font(.headline)
                    .foregroundStyle(.primary)

                GlassCard(radius: Radius.card, padding: Space.md) {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        HStack {
                            Text("当前接口")
                                .font(.system(.callout))
                                .foregroundStyle(TextColor.secondary)
                            Spacer(minLength: Space.xs)
                            Text(hostLabel)
                                .font(.system(.callout))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(2)
                        }

                        divider

                        HStack {
                            Text("本地回环网关")
                                .font(.system(.callout))
                                .foregroundStyle(TextColor.secondary)
                            Spacer()
                            Text(gatewayLabel)
                                .font(.system(.callout))
                                .foregroundStyle(gatewayReady ? StateColor.success : TextColor.secondary)
                        }

                        divider

                        HStack {
                            Text("配置地址")
                                .font(.system(.callout))
                                .foregroundStyle(TextColor.secondary)
                            Spacer()
                            Text(store.configEnabled ? "已启用" : "已关闭")
                                .font(.system(.callout))
                                .foregroundStyle(store.configEnabled ? StateColor.success : TextColor.secondary)
                        }

                        Text(store.configURLString)
                            .font(.system(.caption2))
                            .foregroundStyle(TextColor.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)

                        divider

                        HStack {
                            Text("最近更新")
                                .font(.system(.callout))
                                .foregroundStyle(TextColor.secondary)
                            Spacer()
                            Text(updateLabel)
                                .font(.system(.callout))
                                .foregroundStyle(.primary)
                        }

                        HStack(spacing: Space.sm) {
                            Button {
                                Task { await store.refreshRemoteConfigNow() }
                            } label: {
                                if store.isRefreshingConfig {
                                    ProgressView()
                                } else {
                                    Label("立即刷新", systemImage: "arrow.clockwise")
                                }
                            }
                            .buttonStyle(.momRowPress)
                            .font(.system(.callout))
                            .foregroundStyle(Brand.accentText)
                            .disabled(store.isRefreshingConfig)

                            Button {
                                draftURL = store.configURLString
                                showURLAlert = true
                            } label: {
                                Label("修改地址", systemImage: "pencil")
                            }
                            .buttonStyle(.momRowPress)
                            .font(.system(.callout))
                            .foregroundStyle(Brand.accentText)

                            Button {
                                store.setConfigEnabled(!store.configEnabled)
                            } label: {
                                Text(store.configEnabled ? "关闭" : "开启")
                            }
                            .buttonStyle(.momRowPress)
                            .font(.system(.callout))
                            .foregroundStyle(TextColor.secondary)
                        }
                        .padding(.top, 2)
                    }
                }

                Text("接口域名和版本会自动适配\n官网改了接口路径、密钥这类自动探测不了的东西时，作者会改线上配置\n这里默认已经指向作者的配置地址，一般不用动\n\n想用自己的配置：改成别的 https 地址\n关闭：不再联网拉取线上配置")
                    .font(.system(.caption))
                    .foregroundStyle(TextColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.xxs)
            }
            .padding(Space.margin)
        }
        .navigationTitle("接口与远程配置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // 本地回环 HLS 网关按需启动，设置页打开时不再主动申请本地网络权限。
            gatewayReady = false
            gatewayLabel = "按需启动"
        }
        .alert("修改配置地址", isPresented: $showURLAlert) {
            TextField("https://…", text: $draftURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("取消", role: .cancel) {}
            Button("保存") {
                store.setConfigURL(draftURL)
            }
        } message: {
            Text("只接受 https 地址；保存后会立即拉取一次。")
        }
    }

    private var hostLabel: String {
        guard !store.apiHost.isEmpty else { return "未连接" }
        let host = store.apiHost
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
        return "\(host) /v2.5 · 已学到 \(store.apiHostCount) 个域名"
    }

    private var updateLabel: String {
        guard let date = store.lastConfigUpdate else { return "尚未拉取" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private var divider: some View {
        Rectangle()
            .fill(LineColor.hairline)
            .frame(height: 1)
    }
}

private struct LabeledRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(TextColor.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.footnote)
    }
}

// MARK: - 图片

struct OneRemoteImage: View {
    let urls: [URL]
    private let contentMode: ContentMode
    private let onLoaded: ((UIImage) -> Void)?
    private let showsPlaceholder: Bool
    @AppStorage("mom.privacyMode") private var privacyMode = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var isLoading = true
    @State private var currentKey = ""

    init(
        url: URL?,
        contentMode: ContentMode = .fill,
        showsPlaceholder: Bool = true,
        onLoaded: ((UIImage) -> Void)? = nil
    ) {
        let values = url.map { [$0] } ?? []
        self.urls = values
        self.contentMode = contentMode
        self.showsPlaceholder = showsPlaceholder
        self.onLoaded = onLoaded
        let cached = OneImageLoader.shared.cachedImage(for: values)
        _image = State(initialValue: cached)
        _isLoading = State(initialValue: cached == nil)
        _currentKey = State(initialValue: values.map(\.absoluteString).joined(separator: "|"))
    }

    init(
        urls: [URL],
        contentMode: ContentMode = .fill,
        showsPlaceholder: Bool = true,
        onLoaded: ((UIImage) -> Void)? = nil
    ) {
        self.urls = urls
        self.contentMode = contentMode
        self.showsPlaceholder = showsPlaceholder
        self.onLoaded = onLoaded
        let cached = OneImageLoader.shared.cachedImage(for: urls)
        _image = State(initialValue: cached)
        _isLoading = State(initialValue: cached == nil)
        _currentKey = State(initialValue: urls.map(\.absoluteString).joined(separator: "|"))
    }

    var body: some View {
        ZStack {
            if showsPlaceholder {
                placeholder
            }
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .blur(radius: privacyMode ? 24 : 0)
                    .animation(Motion.control, value: privacyMode)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .center)))
            } else if isLoading {
                ProgressView()
                    .tint(TextColor.secondary)
            }
            if privacyMode, image != nil {
                PrivacyLockOverlay(maxSize: 44)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .contentShape(Rectangle())
        .task(id: urls) {
            await load()
        }
    }

    private func load() async {
        let key = urls.map(\.absoluteString).joined(separator: "|")
        if currentKey == key, image != nil {
            isLoading = false
            return
        }
        if currentKey != key {
            image = nil
            isLoading = true
        }
        currentKey = key
        let loaded = await OneImageLoader.shared.image(for: urls)
        guard !Task.isCancelled, currentKey == key else { return }
        if reduceMotion {
            image = loaded
        } else {
            withAnimation(Motion.coverRatio) {
                image = loaded
            }
        }
        isLoading = false
        if let loaded {
            onLoaded?(loaded)
        }
        if loaded == nil, !urls.isEmpty {
            OneRuntimeLog.write("封面最终失败，候选 \(urls.count) 个")
        }
    }

    private var placeholder: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                Image(systemName: "photo")
                    .foregroundStyle(TextColor.secondary)
            }
    }
}

// MARK: - 表面

private struct OneHeaderIconPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.92 : 1))
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
    }
}

private struct OneChipSurface: ViewModifier {
    let selected: Bool
    var glass: Bool = true

    @ViewBuilder
    func body(content: Content) -> some View {
        if glass {
            if #available(iOS 26.0, *) {
                // 顶部按钮不再用强调色描边标记选中态；当前选项由文案/图标本身表达。
                content
                    .glassEffect(.regular.interactive(), in: Capsule())
            } else {
                content
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(LineColor.hairline, lineWidth: 1)
                    }
            }
        } else {
            content
                .background(
                    selected ? Brand.accent.opacity(0.18) : Color.primary.opacity(0.10),
                    in: Capsule()
                )
                .overlay {
                    Capsule()
                        .strokeBorder(
                            selected ? Brand.accent.opacity(0.90) : Color.primary.opacity(0.12),
                            lineWidth: 0.8
                        )
                }
        }
    }
}

// MARK: - 剧集入口
// 顶部演员入口已删除；这里仅保留剧集目录/详情代码，供后续剧集入口复用。

private struct OneSeriesDirectoryView: View {
    @ObservedObject var store: OneStore
    @Environment(\.dismiss) private var dismiss
    @State private var series: [OneSeries] = []
    @State private var loading = true
    @Namespace private var zoomNamespace

    var body: some View {
        MOMNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if loading {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, Space.xxl)
                    } else if series.isEmpty {
                        Text("暂时没有剧集")
                            .font(.footnote)
                            .foregroundStyle(TextColor.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, Space.xxl)
                    } else {
                        ForEach(series) { item in
                            NavigationLink {
                                OneSeriesDetailView(store: store, series: item)
                                    .momZoomDestination(id: "one-series-\(item.id)", in: zoomNamespace)
                            } label: {
                                HStack(spacing: Space.sm) {
                                    OneRemoteImage(urls: store.imageURLs(item.thumb ?? item.thumbnail))
                                        .frame(width: 76, height: 104)
                                        .clipShape(RoundedRectangle(cornerRadius: OneImageStyle.corner, style: .continuous))
                                        .momZoomSource(id: "one-series-\(item.id)", in: zoomNamespace, cornerRadius: OneImageStyle.corner)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title ?? "未命名剧集")
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                        Text(item.author ?? "")
                                            .font(.caption)
                                            .foregroundStyle(TextColor.secondary)
                                        if let latest = item.latestAt {
                                            Text("更新 \(latest.prefix(10))")
                                                .font(.caption2)
                                                .foregroundStyle(TextColor.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, Space.sm)
                            }
                            .buttonStyle(PressableStyle())
                            Divider().overlay(LineColor.hairline)
                        }
                    }
                }
                .padding(.horizontal, Space.margin)
            }
            .navigationTitle("剧集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .task {
            series = await store.seriesList()
            loading = false
        }
    }
}

private struct OneSeriesDetailView: View {
    @ObservedObject var store: OneStore
    let series: OneSeries
    @State private var loading = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.md) {
                Text(series.title ?? "未命名剧集")
                    .font(.title3.weight(.bold))
                if let detail = store.seriesDetail, let chapters = detail.chapters, !chapters.isEmpty {
                    ForEach(chapters) { chapter in
                        HStack(spacing: Space.sm) {
                            Text("第 \(chapter.chapter ?? 0) 话")
                                .font(.callout.weight(.medium))
                            Text(chapter.title ?? "")
                                .font(.caption)
                                .foregroundStyle(TextColor.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 10)
                        Divider().overlay(LineColor.hairline)
                    }
                } else if loading {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, Space.xxl)
                } else {
                    Text("暂时没有章节")
                        .font(.footnote)
                        .foregroundStyle(TextColor.secondary)
                }
            }
            .padding(Space.margin)
        }
        .background(DetailBackground().ignoresSafeArea())
        .navigationTitle("剧集详情")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await store.loadSeries(id: series.id)
            loading = false
        }
    }
}

// MARK: - One 专区（LTX / FC2）

private struct OneZonesView: View {
    @ObservedObject var store: OneStore
    @ObservedObject private var zoneStore = OneZoneStore.shared
    @Namespace private var zoomNamespace


    var body: some View {
        ZStack(alignment: .top) {
            DynamicBackground()
                .ignoresSafeArea()

            VStack(spacing: 0) {
                zoneSwitcher
                zoneContent
            }
        }
        .navigationTitle("专区")
        .navigationBarTitleDisplayMode(.inline)
        .hidesTabBar()
        .task(id: zoneStore.selected) {
            await zoneStore.load(zoneStore.selected, using: store)
        }
    }

    private var zoneSwitcher: some View {
        HStack(spacing: 8) {
            ForEach(OneZone.allCases) { zone in
                let selected = zoneStore.selected == zone
                Button {
                    zoneStore.selected = zone
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: zone.symbol)
                            .momScaledFont(13, weight: .semibold)
                        Text(zone.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selected ? accentLabel : Color.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .contentShape(Capsule())
                    .modifier(OneGlassCapsule(tint: selected ? Brand.accentControl : nil))
                }
                .buttonStyle(OneHeaderIconPressStyle())
                .accessibilityLabel(zone.title)
            }
        }
        .padding(.horizontal, Space.md)
        .padding(.bottom, Space.xs)
    }

    private var accentLabel: Color {
        Brand.onAccentControl
    }

    @ViewBuilder
    private var zoneContent: some View {
        let zone = zoneStore.selected
        if zoneStore.isLoading(zone), zoneStore.items(for: zone).isEmpty {
            VStack(spacing: Space.sm) {
                ProgressView()
                Text("正在归集 \(zone.title)…")
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let message = zoneStore.error(for: zone), zoneStore.items(for: zone).isEmpty {
            VStack(spacing: Space.sm) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.largeTitle)
                    .foregroundStyle(TextColor.secondary)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") {
                    Task { await zoneStore.load(zone, using: store, force: true) }
                }
                .buttonStyle(PressableStyle())
                .padding(.horizontal, Space.md)
                .padding(.vertical, Space.xs)
                .modifier(OneChipSurface(selected: true))
            }
            .padding(Space.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if zoneStore.items(for: zone).isEmpty {
            VStack(spacing: Space.xs) {
                Image(systemName: "tray")
                    .font(.title)
                    .foregroundStyle(TextColor.secondary)
                Text("暂无 \(zone.keyword) 相关内容")
                    .font(.footnote)
                    .foregroundStyle(TextColor.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            zoneWaterfall(zoneStore.items(for: zone))
        }
    }

    /// 自适应列数排布：按页面宽度决定 2~4 列，封面占满列宽、无额外卡片底色；
    /// 圆角由封面自身宽高实时计算（continuous），大屏小屏都保持 iPadOS / iOS 原生观感。
    private func zoneWaterfall(_ items: [OneArticle]) -> some View {
        ScrollView {
            VStack(spacing: Space.sm) {
                LazyVGrid(
                    columns: [
                        GridItem(.adaptive(minimum: 150, maximum: 240), spacing: Space.sm, alignment: .top)
                    ],
                    alignment: .center,
                    spacing: Space.md
                ) {
                    ForEach(items) { article in
                        NavigationLink {
                            OneDetailView(store: store, seed: article)
                                .momZoomDestination(id: "one-zone-\(article.id)", in: zoomNamespace)
                        } label: {
                            OneZoneCard(
                                store: store,
                                article: article,
                                zoomID: "one-zone-\(article.id)",
                                zoomNamespace: zoomNamespace
                            )
                        }
                        .buttonStyle(PressableStyle())
                        .simultaneousGesture(TapGesture().onEnded {
                            store.prefetchDetailDependencies(seed: article)
                        })
                    }
                }
                Text("共 \(items.count) 条")
                    .font(.caption2)
                    .foregroundStyle(TextColor.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, Space.xs)
            }
            .padding(.horizontal, Space.margin)
            .padding(.top, Space.sm)
            .padding(.bottom, Space.xxl)
        }
    }
}

/// 专区封面自适应圆角：随封面实际宽度在 10~18pt 之间连续变化，风格与液态玻璃卡片一致。
private struct OneAdaptiveCoverShape: Shape {
    func path(in rect: CGRect) -> Path {
        let base = min(rect.width, rect.height) * 0.075
        let radius = min(18, max(10, base))
        return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
    }
}

private struct OneZoneCard: View {
    @ObservedObject var store: OneStore
    let article: OneArticle
    var zoomID: String? = nil
    var zoomNamespace: Namespace.ID? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var aspectRatio: CGFloat

    init(
        store: OneStore,
        article: OneArticle,
        zoomID: String? = nil,
        zoomNamespace: Namespace.ID? = nil
    ) {
        self.store = store
        self.article = article
        self.zoomID = zoomID
        self.zoomNamespace = zoomNamespace
        let urls = store.imageURLs(for: article)
        if let cached = OneImageLoader.shared.cachedImage(for: urls),
           cached.size.width > 0, cached.size.height > 0 {
            _aspectRatio = State(initialValue: Self.clamped(cached.size.width / cached.size.height))
        } else {
            _aspectRatio = State(initialValue: 3.0 / 4.0)
        }
    }

    private static func clamped(_ ratio: CGFloat) -> CGFloat {
        min(max(ratio, 0.55), 1.9)
    }

    @ViewBuilder
    private var cover: some View {
        if let zoomID, let zoomNamespace {
            coverBase
                .momZoomSource(id: zoomID, in: zoomNamespace, cornerRadius: ZoomCorner.hero)
        } else {
            coverBase
        }
    }

    private var coverBase: some View {
        Color.clear
            .aspectRatio(aspectRatio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                OneRemoteImage(
                    urls: store.imageURLs(for: article),
                    contentMode: .fill,
                    showsPlaceholder: false,
                    onLoaded: { image in
                        guard image.size.width > 0, image.size.height > 0 else { return }
                        let next = Self.clamped(image.size.width / image.size.height)
                        if abs(next - aspectRatio) > 0.01 {
                            withAnimation(reduceMotion ? nil : Motion.coverRatio) {
                                aspectRatio = next
                            }
                        }
                    }
                )
            }
            .clipShape(OneAdaptiveCoverShape())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            cover

            Text(article.displayTitle)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !article.publishedDay.isEmpty {
                Text(article.publishedDay)
                    .font(.caption2)
                    .foregroundStyle(TextColor.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
