import Foundation
import Security
import MOMDesign

// MARK: - 会话存储

enum OneKeychain {
    // 与上游 One 的 Keychain 服务名对齐；旧版本服务名只用于一次性迁移。
    private static let service = "com.ios151.one.account"
    private static let account = "login"
    private static let legacyService = "com.hzs.mom.one"
    private static let legacyAccount = "session"

    static func read() -> Data? {
        if let data = read(service: service, account: account) { return data }
        if let data = read(service: legacyService, account: legacyAccount) {
            write(data)
            delete(service: legacyService, account: legacyAccount)
            return data
        }
        return nil
    }

    static func write(_ data: Data) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard status == errSecItemNotFound else { return }

        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(insert as CFDictionary, nil)
    }

    static func delete() {
        delete(service: service, account: account)
        delete(service: legacyService, account: legacyAccount)
    }

    private static func read(service: String, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

enum OneSessionStore {
    private static let defaultsKey = "mom.one.session"

    static func load() -> OneSession {
        if let data = OneKeychain.read(),
           let session = try? JSONDecoder().decode(OneSession.self, from: data) {
            return session
        }
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let session = try? JSONDecoder().decode(OneSession.self, from: data) {
            return session
        }
        return .fresh()
    }

    static func save(_ session: OneSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        OneKeychain.write(data)
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

    static func clear() {
        OneKeychain.delete()
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    /// 删除内置抓包账号功能后的一次性迁移：清掉旧版本遗留的自动登录开关
    /// 与已保存会话，升级后回到全新游客身份，不再沿用该账号。
    static func purgeLegacyBuiltinSessionIfNeeded() {
        let key = "mom.one.removedBuiltinAccountMigration"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
        defaults.removeObject(forKey: "mom.one.builtinAccountAutoLogin")
        clear()
    }
}

// MARK: - 内容类型

/// One 上游的两个独立入口：
/// - `film` 是「发现-影视」，对应 `article/discovery` 的 model 3；
/// - `vod` 是「点播」，对应 model 6。
/// 两者共用月份主控，但取数、分类计数、列表快照必须完全分开。
enum OneContentKind: String, CaseIterable, Identifiable {
    case film
    case vod

    var id: String { rawValue }

    var title: String {
        switch self {
        case .film: return "影视"
        case .vod: return "点播"
        }
    }

    var modelIDs: [Int] {
        switch self {
        case .film: return [3]
        case .vod: return [6]
        }
    }

    var primaryModelID: Int { modelIDs[0] }
}

// MARK: - 状态

enum OneCalendarMode: Equatable {
    case month
    case day
}


@MainActor
final class OneStore: ObservableObject {
    /// 进程内唯一实例：退出详情 / 退出模块再进入时直接复用整月瀑布流，不重新拉取。
    static let shared = OneStore()
    enum LoadState: Equatable {
        case idle
        case loading
        case ready
        case failed(String)
    }

    @Published private(set) var state: LoadState = .idle
    @Published private(set) var feed: [OneArticle] = []
    @Published private(set) var tags: [OneTag] = []
    @Published private(set) var user: OneUser?
    @Published private(set) var configSource = "内置兜底"
    @Published private(set) var notice: String?
    @Published private(set) var isLoadingMore = false
    @Published private(set) var errorText: String?
    @Published private(set) var loginMessage: String?
    @Published private(set) var isLoggingIn = false
    @Published private(set) var comments: [OneComment] = []
    @Published private(set) var commentsLoading = false
    @Published private(set) var commentsHasMore = false
    @Published private(set) var seriesDetail: OneSeriesDetail?
    /// 合集全时间线搜索结果缓存：key 为归一化标题；每拉到一页立即更新，详情页观察 store 即实时刷新。
    @Published private(set) var collectionCache: [String: [OneArticle]] = [:]
    @Published private(set) var updateInfo: OneUpdateInfo?
    @Published private(set) var archiveMonths: [Date] = []
    /// 当前整月快照里每个分类的条目数，key 为归一化后的分类名。
    @Published private(set) var monthCategoryCounts: [String: Int] = [:]
    /// 归一化分类名 → 展示名，保留上游标签的原始大小写。
    @Published private(set) var monthCategoryNames: [String: String] = [:]
    @Published private(set) var monthArchive: [OneArticle] = []
    /// 每次切换月份、分类或刷新都会推进代际；
    /// 旧请求返回时直接丢弃，避免快速切月时旧分页写进新列表。
    private var loadEpoch = 0
    @Published private(set) var apiHost = ""
    @Published private(set) var apiHostCount = 0
    @Published private(set) var pathOverrides: [String: String] = [:]
    @Published private(set) var hasRemoteCrypto = false
    @Published private(set) var configURLString = OneConfigLoader.defaultRemoteURL.absoluteString
    @Published private(set) var configEnabled = true
    @Published private(set) var lastConfigUpdate: Date?
    @Published private(set) var isRefreshingConfig = false
    private var commentsPage = 1

    @Published private(set) var selectedTag: OneTag?
    /// 默认就是当前月份的“全部分类”，不再提供全部时间线入口。
    @Published private(set) var selectedMonth = Date()
    /// “日历”主控：整月 / 按日（iOS 原生日历）。
    @Published private(set) var calendarMode: OneCalendarMode = .month
    @Published private(set) var selectedDay: Date = Date()

    /// 5.1 `OneDemandCategoryWhitelist`：去掉「抽奖」后的六个点播分类，顺序即展示顺序。
    static let requiredCategoryTitles = ["欧美", "日本", "LTX破解", "国产", "AI短剧", "直播"]
    /// 分类上限放宽到 60，避免整月 798 条里的长尾标签被过小名额截断。
    static let monthCategoryLimit = 60
    static let monthPageSize = 100
    /// 上游 12 月点播实测 798 条，4 页只够 400 条；上限放宽到 12 页。
    static let maxPagesPerModel = 12
    /// 4 路并发翻页：每个 TaskGroup 窗口最多同时请求 4 页。
    static let pageConcurrency = 4

    private let configURLKey = "mom.one.configURL"
    private let configEnabledKey = "mom.one.configEnabled"
    private let configLoader = OneConfigLoader()
    private var config = OneEffectiveConfig.default
    private var session = OneSession.fresh()
    private var client: OneAPIClient?
    private var started = false
    private var serverDate = Date()
    private var zoneCache: [String: [OneArticle]] = [:]
    private var zoneInflight: [String: Task<[OneArticle], Error>] = [:]
    private var snapshotLoadedAt: Date?
    private var collectionInflight: [String: Task<Void, Never>] = [:]
    private var seriesDetailCache: [Int: OneSeriesDetail] = [:]
    private var seriesDetailInflight: [Int: Task<OneSeriesDetail?, Never>] = [:]
    private var detailCache: [Int: OneArticle] = [:]

    init() {
        apiHost = OneEffectiveConfig.default.hosts.first?.absoluteString ?? ""
        apiHostCount = OneEffectiveConfig.default.hosts.count
        if let stored = UserDefaults.standard.string(forKey: configURLKey), !stored.isEmpty {
            configURLString = stored
        }
        if UserDefaults.standard.object(forKey: configEnabledKey) != nil {
            configEnabled = UserDefaults.standard.bool(forKey: configEnabledKey)
        }
        // 冷启动先铺持久化整月快照，首帧即有封面瀑布流；随后 start() 后台增量更新。
        if let snapshot = OneFeedSnapshotStore.loadFeed(maxAge: 7 * 24 * 60 * 60) {
            if let month = Self.monthFormatter.date(from: snapshot.monthKey) {
                selectedMonth = startOfMonth(month)
                selectedDay = startOfDay(Date())
            }
            monthArchive = snapshot.articles
            rebuildMonthCategories()
            applyFilteredFeed()
            state = .ready
            snapshotLoadedAt = snapshot.savedAt
        }
    }

    // MARK: 日期格式

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let serverFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM"
        return formatter
    }()

    private static let monthTitleFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy年M月"
        return formatter
    }()

    private static let monthShortFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "M月"
        return formatter
    }()

    private static let dayShortFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "M/d"
        return formatter
    }()

    private static let dayTitleFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()

    private func startOfMonth(_ date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let components = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: components) ?? date
    }

    private func startOfDay(_ date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return calendar.date(from: components) ?? date
    }

    /// 视频月份：优先使用 article/last/date 得到归档范围；接口只给出近期日期时
/// 退回 60 个月，避免又被固定 12 个月截断。
    var monthDates: [Date] {
        if archiveMonths.count > 12 { return archiveMonths }
        let current = startOfMonth(serverDate)
        return (0..<60).compactMap { offset in
            Calendar.current.date(byAdding: .month, value: -offset, to: current)
        }
    }

    var selectedMonthKey: String {
        Self.monthFormatter.string(from: selectedMonth)
    }

    /// 首页瀑布流的滚动记忆键：影视与点播已合并，月份 / 分类切换视为新列表，
    /// 返回详情前保存的偏移只属于同一筛选组合。
    var selectedDayKey: String {
        Self.dayFormatter.string(from: selectedDay)
    }

    var feedScrollKey: String {
        let dayKey = calendarMode == .day ? selectedDayKey : ""
        return Self.feedScrollKey(monthKey: selectedMonthKey, dayKey: dayKey, tagID: selectedTag?.id)
    }

    private static func feedScrollKey(monthKey: String, dayKey: String, tagID: Int?) -> String {
        "one|\(monthKey)|\(dayKey)|\(tagID ?? 0)"
    }

    /// 顶栏月份主控的显示文案，明确“先选月份，再看该月分类”。
    var selectedMonthTitle: String {
        Self.monthTitleFormatter.string(from: selectedMonth)
    }

    /// 日历按钮文案：整月显示“日历 · M月”，按日显示“日历 · M/d”。
    var calendarChipTitle: String {
        switch calendarMode {
        case .month:
            return "日历 · \(Self.monthShortFormatter.string(from: selectedMonth))"
        case .day:
            return "日历 · \(Self.dayShortFormatter.string(from: selectedDay))"
        }
    }

    /// 列表分组标题：按日模式显示当天日期。
    var feedSectionTitle: String {
        if let selectedTag { return selectedTag.displayTitle }
        if calendarMode == .day {
            return Self.dayTitleFormatter.string(from: selectedDay)
        }
        return "全部内容"
    }

    /// 按日模式下当前选中日期的全部条目。
    private var baseArchive: [OneArticle] {
        guard calendarMode == .day else { return monthArchive }
        let key = selectedDayKey
        return monthArchive.filter { $0.publishedDay == key }
    }

    var selectedMonthStartKey: String {
        let first = startOfMonth(selectedMonth)
        return Self.dayFormatter.string(from: first)
    }

    /// 服务端“今天”，用于月份选择上限。
    var latestAvailableDate: Date { serverDate }

    // MARK: 启动

    func start() async {
        guard !started else { return }
        started = true
        let hasSnapshot = !monthArchive.isEmpty
        if !hasSnapshot {
            state = .loading
        }
        errorText = nil
        // 页面退出会取消 `.task`；若恰好在加载中被取消，旧实现会把 started 永久
        // 留在 true、state 留在 .loading，再次进入 One 就卡在“正在连接 One…”。
        defer {
            if Task.isCancelled {
                started = false
                if case .loading = state { state = .idle }
            }
        }

        // 启动不被 gist 阻塞：先用本地缓存/内置配置，远端配置在首屏之后刷新。
        let cached = configLoader.cached()
        config = OneEffectiveConfig.merge(cached)
        configSource = cached == nil ? "内置兜底" : "本地缓存"
        if let notice = config.notice, !notice.isEmpty {
            self.notice = notice
        }
        OneSessionStore.purgeLegacyBuiltinSessionIfNeeded()
        session = OneSessionStore.load()
        client = OneAPIClient(config: config, session: session)

        await bootstrap()
        guard client != nil, user != nil, !Task.isCancelled else { return }
        // 进入 One 模块即静默预热专区：不等待月度瀑布流加载完，后台并行拉取 LTX / FC2 与封面。
        OneZoneStore.shared.preloadIfNeeded(using: self)

        await loadTags()
        let fresh = snapshotLoadedAt.map { Date().timeIntervalSince($0) < 300 } ?? false
        if hasSnapshot, fresh, !monthArchive.isEmpty {
            state = .ready
        } else {
            await load(reset: true)
        }
        // 月份归档范围不阻塞首屏；菜单先用 60 个月兜底，拿到服务端范围后再更新。
        Task { await loadArchiveMonths() }
        Task { await refreshRemoteConfig() }
    }

    /// 视频月份菜单不再固定截断 12 个月；用服务端最后内容日期反推完整范围。
    private func loadArchiveMonths() async {
        guard let client else { return }
        do {
            guard let raw = try await client.lastArticleDate(), !raw.isEmpty else { return }
            let date = Self.dayFormatter.date(from: String(raw.prefix(10)))
                ?? Self.serverFormatter.date(from: raw)
            guard let earliest = date else { return }
            let current = startOfMonth(serverDate)
            var cursor = current
            let first = startOfMonth(earliest)
            var months: [Date] = []
            while cursor >= first, months.count < 240 {
                months.append(cursor)
                guard let previous = Calendar.current.date(byAdding: .month, value: -1, to: cursor) else { break }
                cursor = previous
            }
            if months.count > 12 {
                archiveMonths = months
            }
        } catch {
            // 月份是增强项，失败时继续使用最近 12 个月兜底。
        }
    }

    private func refreshRemoteConfig() async {
        guard configEnabled else { return }
        isRefreshingConfig = true
        defer { isRefreshingConfig = false }
        let url = URL(string: configURLString) ?? OneConfigLoader.defaultRemoteURL
        let loader = OneConfigLoader(remoteURL: url)
        let loaded = await loader.load()
        configSource = loaded.source
        config = loaded.config
        client?.update(config: config)
        applyConfigSummary()
        lastConfigUpdate = Date()
        if let notice = loaded.config.notice, !notice.isEmpty {
            self.notice = notice
        }
    }

    func refreshRemoteConfigNow() async {
        await refreshRemoteConfig()
    }

    func setConfigURL(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), url.scheme == "https" else { return }
        configURLString = trimmed
        UserDefaults.standard.set(trimmed, forKey: configURLKey)
        Task { await refreshRemoteConfigNow() }
    }

    func setConfigEnabled(_ enabled: Bool) {
        configEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: configEnabledKey)
        if enabled {
            Task { await refreshRemoteConfigNow() }
        }
    }

    private func applyConfigSummary() {
        let current = client?.currentConfig() ?? config
        apiHost = current.hosts.first?.absoluteString ?? ""
        apiHostCount = current.hosts.count
        pathOverrides = current.paths
        hasRemoteCrypto = current.crypto != nil
        updateInfo = current.update
    }

    func retry() async {
        if client == nil {
            started = false
            await start()
            return
        }
        await bootstrap()
        await load(reset: true)
    }

    private func bootstrap() async {
        guard let client else {
            state = .failed("客户端未初始化")
            return
        }

        do {
            let result = try await client.bootstrap()
            if result.user == nil {
                throw OneError.decoding("bootstrap 未返回用户")
            }
            apply(result)
        } catch let error as OneError {
            guard !isCancellation(error) else { return }
            if case .unauthorized = error {
                session.token = ""
                session.userKey = ""
                session.user = nil
                client.update(session: session)
                do {
                    let result = try await client.bootstrap()
                    apply(result)
                    return
                } catch {
                    guard !isCancellation(error) else { return }
                    state = .failed(error.localizedDescription)
                    note(error)
                    return
                }
            }
            if monthArchive.isEmpty {
                state = .failed(error.localizedDescription)
            } else {
                state = .ready
            }
            note(error)
        } catch {
            guard !isCancellation(error) else { return }
            if monthArchive.isEmpty {
                state = .failed(error.localizedDescription)
            } else {
                state = .ready
            }
            note(error)
        }
    }

    private func apply(_ bootstrap: OneBootstrap) {
        guard let user = bootstrap.user else { return }

        self.user = user
        session.user = user
        if let token = user.token, !token.isEmpty {
            session.token = token
        }
        if let key = user.userKey {
            session.userKey = key
        }

        if let domain = bootstrap.domain {
            client?.update(domain: domain)
            if let hosts = domain.image, !hosts.isEmpty {
                var seen = Set(config.imageHosts.map(\.absoluteString))
                config.imageHosts += hosts.filter { seen.insert($0).inserted }.compactMap(URL.init(string:))
            }
            if let hosts = domain.video, !hosts.isEmpty {
                var seen = Set(config.videoHosts.map(\.absoluteString))
                config.videoHosts += hosts.filter { seen.insert($0).inserted }.compactMap(URL.init(string:))
            }
            if let hosts = domain.videoHls, !hosts.isEmpty {
                var seen = Set(config.hlsHosts.map(\.absoluteString))
                let merged = config.hlsHosts.map(\.absoluteString) + hosts.filter { seen.insert($0).inserted }
                config.hlsHosts = merged.compactMap(URL.init(string:))
            }
        }

        if let time = bootstrap.serverTime, let date = Self.serverFormatter.date(from: time) {
            serverDate = date
            if state == .idle || state == .loading {
                selectedMonth = startOfMonth(date)
                selectedDay = startOfDay(date)
            }
        }
        if let notice = bootstrap.notice, !notice.isEmpty {
            self.notice = notice
        }

        config = client?.currentConfig() ?? config
        applyConfigSummary()
        client?.update(session: session)
        OneSessionStore.save(session)
    }

    // MARK: 列表

    func select(tag: OneTag?) async {
        guard selectedTag?.id != tag?.id else { return }
        MOMScrollOffsetMemory.shared.set(
            0,
            for: Self.feedScrollKey(
                monthKey: selectedMonthKey,
                dayKey: calendarMode == .day ? selectedDayKey : "",
                tagID: tag?.id
            )
        )
        selectedTag = tag
        applyFilteredFeed()
    }

    /// 日历切月：切月先清空旧月视图并让进行中的旧请求失效，
    /// 再按新月份重建分类清单和整月数据。同月切分类只走 `select(tag:)` 本地筛选。
    func select(month: Date) async {
        await select(calendarMonth: month, day: nil)
    }

    /// 日历按日：在已加载的整月快照里直接按 `publishedDay` 归集当天视频；
    /// 跨月时自动切到目标月份后保留按日筛选。
    func select(day: Date) async {
        await select(calendarMonth: startOfMonth(day), day: startOfDay(day))
    }

    private func select(calendarMonth: Date, day: Date?) async {
        let target = startOfMonth(calendarMonth)
        let targetMode: OneCalendarMode = day == nil ? .month : .day
        let targetDay = day.map(startOfDay) ?? startOfMonth(target)
        let targetDayKey = targetMode == .day ? Self.dayFormatter.string(from: targetDay) : ""

        if target == selectedMonth {
            let sameMode = calendarMode == targetMode
            let sameDay = Calendar.current.isDate(selectedDay, inSameDayAs: targetDay)
            guard !sameMode || !sameDay else { return }
            MOMScrollOffsetMemory.shared.set(
                0,
                for: Self.feedScrollKey(
                    monthKey: Self.monthFormatter.string(from: target),
                    dayKey: targetDayKey,
                    tagID: nil
                )
            )
            calendarMode = targetMode
            selectedDay = targetDay
            selectedTag = nil
            rebuildMonthCategories()
            applyFilteredFeed()
            return
        }

        MOMScrollOffsetMemory.shared.set(
            0,
            for: Self.feedScrollKey(
                monthKey: Self.monthFormatter.string(from: target),
                dayKey: targetDayKey,
                tagID: nil
            )
        )
        loadEpoch &+= 1
        selectedMonth = target
        calendarMode = targetMode
        selectedDay = targetDay
        selectedTag = nil
        monthArchive = []
        monthCategoryCounts = [:]
        monthCategoryNames = [:]
        feed = []
        errorText = nil
        state = .loading
        await loadTags()
        await load(reset: true)
    }

    func refresh() async {
        MOMScrollOffsetMemory.shared.set(0, for: feedScrollKey)
        await load(reset: true)
    }

    /// 整月取数：当前入口的 model（影视 3 / 点播 6），每页 100 条。
    /// 第 1 页确认该 model 是否还有下一页；后续按 4 路并发窗口翻到 12 页。
    /// 12 月点播上游实测 798 条，旧上限 4 页只能拿到 400 条；叠加 `isPreviewOnly` 误过滤后只剩 6 条，这是此前数量和种类不全的两个根因。
    /// 分类不在请求阶段过滤，全部基于整月快照本地派生和筛选。
    /// 单页请求带 3 次退避重试。上游偶尔会在某页返回 502/超时，
    /// 旧实现把这种错误当成“到底了”，直接清掉游标，导致 796 条只取到前几百条。
    private static func discoveryPage(
        client: OneAPIClient,
        model: Int,
        page: Int,
        start: String
    ) async throws -> [OneArticle] {
        var lastError: Error?
        for attempt in 0..<3 {
            if Task.isCancelled { throw CancellationError() }
            do {
                let items = try await client.discovery(
                    modelId: model,
                    page: page,
                    startDate: start,
                    size: monthPageSize
                )
                // 非末页返回空列表通常是上游瞬时空响应，不应当作分页结束。
                if items.isEmpty, page < maxPagesPerModel, attempt < 2 {
                    lastError = NSError(
                        domain: "MOM.One",
                        code: 204,
                        userInfo: [NSLocalizedDescriptionKey: "第 \(page) 页空响应"]
                    )
                    try? await Task.sleep(nanoseconds: UInt64(250_000_000 * (attempt + 1)))
                    continue
                }
                return items
            } catch {
                lastError = error
                let ns = error as NSError
                if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled {
                    throw error
                }
                try? await Task.sleep(nanoseconds: UInt64(300_000_000 * (attempt + 1)))
            }
        }
        throw lastError ?? NSError(
            domain: "MOM.One",
            code: 500,
            userInfo: [NSLocalizedDescriptionKey: "第 \(page) 页请求失败"]
        )
    }

    func load(reset: Bool) async {
        guard reset else { return }
        guard let client else {
            let message = "内容配置尚未就绪，请稍后重试"
            errorText = message
            state = .failed(message)
            return
        }
        loadEpoch &+= 1
        let epoch = loadEpoch
        // 刷新时保留已有快照，避免整页瀑布流先清空再重拉；只有切月在 select() 中显式清空。
        if monthArchive.isEmpty {
            state = .loading
        }
        errorText = nil
        isLoadingMore = true
        defer { isLoadingMore = false }

        let start = selectedMonthStartKey
        // 影视（model 3）与点播（model 6）合并为一个整月列表，打开即展示两类全部内容。
        let models = OneContentKind.allCases.flatMap(\.modelIDs)
        var firstPages: [Int: [OneArticle]] = [:]
        var firstErrors: [Int: String] = [:]

        await withTaskGroup(of: (Int, [OneArticle], String?).self) { group in
            for model in models {
                group.addTask {
                    do {
                        let items = try await Self.discoveryPage(
                            client: client,
                            model: model,
                            page: 1,
                            start: start
                        )
                        return (model, items, nil)
                    } catch {
                        return (model, [], error.localizedDescription)
                    }
                }
            }
            for await (model, items, message) in group {
                firstPages[model] = items
                if let message { firstErrors[model] = message }
            }
        }

        guard epoch == loadEpoch else { return }
        var pagesByModel: [Int: [[OneArticle]]] = [:]
        for model in models {
            pagesByModel[model] = [firstPages[model] ?? []]
        }

        // 只有第 1 页满 100 条才继续翻页；影视当前整月十几条，不会发出无意义的 2..12 页。
        // 首屏先发布第 1 页：798 条要翻 8 页，旧实现等全部页回来才赋值，
        // 用户会先盯着空列表十几秒。这里先显示首批 100 条，后续页继续追加。
        var initial: [OneArticle] = []
        var initialSeen = Set<Int>()
        for model in models {
            for item in firstPages[model] ?? [] where initialSeen.insert(item.id).inserted {
                initial.append(item)
            }
        }
        if !initial.isEmpty {
            initial.sort { lhs, rhs in
                let left = lhs.publishedAt ?? ""
                let right = rhs.publishedAt ?? ""
                if left != right { return left > right }
                return lhs.id > rhs.id
            }
            monthArchive = initial
            rebuildMonthCategories()
            applyFilteredFeed()
            state = .ready
        }

        var nextPages: [Int: Int] = [:]
        for model in models where (firstPages[model]?.count ?? 0) >= Self.monthPageSize {
            nextPages[model] = 2
        }

        while !nextPages.isEmpty {
            guard epoch == loadEpoch else { return }
            var batch: [(model: Int, page: Int)] = []
            // 每个 model 各取一个页码，窗口最多 4 路；单 model 时就是 4 页并发。
            while batch.count < Self.pageConcurrency {
                var added = false
                for model in models {
                    guard batch.count < Self.pageConcurrency,
                          let page = nextPages[model],
                          page <= Self.maxPagesPerModel else { continue }
                    batch.append((model, page))
                    nextPages[model] = page + 1
                    added = true
                }
                if !added { break }
            }
            guard !batch.isEmpty else { break }

            var pageResults: [(model: Int, page: Int, items: [OneArticle], message: String?)] = []
            await withTaskGroup(of: (Int, Int, [OneArticle], String?).self) { group in
                for request in batch {
                    group.addTask {
                        do {
                            let items = try await Self.discoveryPage(
                                client: client,
                                model: request.model,
                                page: request.page,
                                start: start
                            )
                            return (request.model, request.page, items, nil)
                        } catch {
                            return (request.model, request.page, [], error.localizedDescription)
                        }
                    }
                }
                for await result in group {
                    pageResults.append((
                        model: result.0,
                        page: result.1,
                        items: result.2,
                        message: result.3
                    ))
                }
            }

            guard epoch == loadEpoch else { return }
            for result in pageResults.sorted(by: { $0.page < $1.page }) {
                pagesByModel[result.model, default: []].append(result.items)
                if let message = result.message, firstErrors[result.model] == nil {
                    firstErrors[result.model] = message
                }
                // 只有成功拿到短页才代表到底；单页失败不能清游标，
                // 否则会把后面的 4 页全部丢掉。
                if result.message == nil, result.items.count < Self.monthPageSize {
                    nextPages[result.model] = nil
                } else if result.message != nil {
                    let next = result.page + 1
                    nextPages[result.model] = next <= Self.maxPagesPerModel ? next : nil
                }
            }
        }

        guard epoch == loadEpoch else { return }

        var collected: [OneArticle] = []
        var seen = Set<Int>()
        for model in models {
            for pageItems in pagesByModel[model] ?? [] {
                for item in pageItems {
                    // 上游当前把完整可播地址放在 preview_video / video_file 同一路径，
                    // video_download 经常为空；旧 `isPreviewOnly` 会把 798 条里的 792 条
                    // 全部过滤掉，列表只剩 6 条。这里只按 id 去重，是否可播交给播放器预检。
                    guard !seen.contains(item.id) else { continue }
                    seen.insert(item.id)
                    collected.append(item)
                }
            }
        }

        guard epoch == loadEpoch else { return }
        if collected.isEmpty, let firstErrorMessage = models.compactMap({ firstErrors[$0] }).first {
            if monthArchive.isEmpty {
                state = .failed(firstErrorMessage)
                errorText = firstErrorMessage
            } else {
                // 已有持久化快照时保留整页瀑布流，后台刷新失败不退回空态。
                state = .ready
                errorText = nil
                note(OneError.transport("刷新失败，已保留缓存：\(firstErrorMessage)"))
            }
            return
        }

        collected.sort { lhs, rhs in
            let left = lhs.publishedAt ?? ""
            let right = rhs.publishedAt ?? ""
            if left != right { return left > right }
            return lhs.id > rhs.id
        }
        monthArchive = collected
        rebuildMonthCategories()
        applyFilteredFeed()
        state = .ready
        snapshotLoadedAt = Date()
        OneFeedSnapshotStore.saveFeed(monthKey: Self.monthFormatter.string(from: selectedMonth), articles: collected)
        // 同期并发预取首批 100 条封面候选列表（每个条目内部按候选镜像竞速），
        // 首次打开列表先可见项已命中内存，二次进入直接命中持久盘。
        let warmLists = collected.prefix(100).map { imageURLs(for: $0) }.filter { !$0.isEmpty }
        if !warmLists.isEmpty {
            Task.detached(priority: .utility) {
                await OneImageLoader.shared.prefetch(warmLists, concurrency: 12)
            }
        }
    }

    func loadMoreIfNeeded(current article: OneArticle) async {
        // 当前入口的整月数据已在 load(reset:) 一次取全（最多 12 页 × 100 条）；
        // 同月切分类只做本地过滤，不再翻页或重新请求。
    }

    /// 页面切换、下拉刷新会取消旧 URLSession 请求；取消不是网络故障，
    /// 不能把 "cancelled" 写进顶部错误横幅。
    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    @discardableResult
    private func note(_ error: Error) -> Bool {
        guard !isCancellation(error) else { return false }
        errorText = error.localizedDescription
        return true
    }

    /// 5.1 `previewOnly:`：只给预告片、没有完整版的条目不计入视频列表和分类数。
    private func isPreviewOnly(_ article: OneArticle) -> Bool {
        if let download = article.videoDownload?.trimmingCharacters(in: .whitespacesAndNewlines),
           !download.isEmpty {
            return false
        }
        let file = article.videoFile?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let preview = article.previewVideo?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if file.isEmpty { return !preview.isEmpty }
        if !preview.isEmpty, preview == file { return true }
        return file.range(
            of: #"preview|sample|_pr\.mp4|-pr\.mp4"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    /// 整月快照到达后，按 5.1 `monthCategoryNamesForItems` 的口径重建分类索引：
    /// 条目标签 + 直播/地域兜底；固定六类优先，其余标签至少 2 条才成类，总数最多 24。
    private func rebuildMonthCategories() {
        var counts: [String: Int] = [:]
        var names: [String: String] = [:]
        for article in baseArchive {
            for title in categoryTitles(for: article) {
                let key = normalizedTag(title)
                guard !key.isEmpty else { continue }
                counts[key, default: 0] += 1
                names[key] = title
            }
        }
        monthCategoryCounts = counts
        monthCategoryNames = names

        if let selectedTag {
            let key = normalizedTag(selectedTag.displayTitle)
            if counts[key, default: 0] <= 0 {
                self.selectedTag = nil
            }
        }
    }

    /// 5.1 `categoryNamesForArticle`：直播标记 + article tags + classifyPart 地域兜底。
    private func categoryTitles(for article: OneArticle) -> Set<String> {
        var names = Set<String>()
        for value in article.allTags {
            let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { names.insert(title) }
        }
        switch classifyPart(article) {
        case .live:
            names.insert("直播")
        case .us:
            names.insert("欧美")
        case .jp:
            names.insert("日本")
        case .cn:
            names.insert("国产")
        }
        names.remove("全部")
        names.remove("抽奖")
        return names
    }

    private enum OnePart {
        case live, us, jp, cn
    }

    /// 移植 5.1 `classifyPart:`：标题强特征优先，其次标签计数，最后默认国产。
    private func classifyPart(_ article: OneArticle) -> OnePart {
        let title = (article.title ?? "").lowercased()
        if title.contains("[one直播") || title.contains("one直播") { return .live }
        if matches(#"p站|onlyfans|fansly|faphouse|推特|pornhub|blacked|brazzers|vixen|tushy"#, title) {
            return .us
        }
        if matches(#"ai短剧|短剧|探花|门事件|微密圈|抖音|快手|91|抖阴|杏吧|麻豆|天美|糖心|精东|国语|华语|国产精品"#, title) {
            return .cn
        }
        if matches(#"[\u3040-\u30ff]"#, title) { return .jp }
        if matches(#"\b[a-z]{2,5}[-_]\d{2,5}\b"#, title) { return .jp }

        let usTags: Set<String> = ["欧美", "美国", "英国", "德国", "法国", "俄罗斯", "乌克兰", "巴西", "拉美", "拉丁", "加拿大", "澳洲", "印度", "泰国", "越南", "菲律宾", "印尼", "马来西亚", "阿拉伯", "异域", "土耳其", "以色列", "韩国", "黑人", "金发", "白人", "外国"]
        let cnTags: Set<String> = ["国产", "国语", "华语", "国产精品", "港台", "台湾", "香港", "新加坡"]
        let jpTags: Set<String> = ["日本", "日系", "日韩", "日本无码", "日本精品"]
        var us = 0, cn = 0, jp = 0
        for tag in article.allTags {
            if usTags.contains(tag) { us += 1 }
            else if cnTags.contains(tag) { cn += 1 }
            else if jpTags.contains(tag) { jp += 1 }
        }
        if us > 0, us >= jp, us >= cn { return .us }
        if jp > 0, jp >= cn { return .jp }
        return .cn
    }

    private func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private func matchesSelectedTag(_ article: OneArticle) -> Bool {
        guard let tag = selectedTag else { return true }
        let target = normalizedTag(tag.displayTitle)
        return categoryTitles(for: article).contains {
            normalizedTag($0) == target
        }
    }

    private func normalizedTag(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 分类菜单：固定六类 + 整月快照派生标签（至少 2 条，最多 24 类）。
    /// 上游 `getDemandTagList` 返回的真实 id 能对上时沿用，缺项用稳定负 id 兜底。
    var availableTags: [OneTag] {
        var result: [OneTag] = []
        for (index, title) in Self.requiredCategoryTitles.enumerated() {
            if let loaded = tags.first(where: {
                normalizedTag($0.displayTitle) == normalizedTag(title)
            }) {
                result.append(loaded)
            } else {
                result.append(OneTag(id: -9000 - index, sort: index + 1, title: title))
            }
        }

        // 分类菜单只保留上游六类（欧美 / 日本 / LTX破解 / 国产 / AI短剧 / 直播）。
        // 当前月份合并快照中计数为 0 的分类不显示，月份切换后随月份数据自动增减。
        return result.filter { categoryCount(for: $0) > 0 }
    }

    /// 分类条目数直接来自当前内容类型的整月快照。
    func categoryCount(for tag: OneTag?) -> Int {
        guard let tag else { return baseArchive.count }
        let key = normalizedTag(tag.displayTitle)
        return monthCategoryCounts[key] ?? 0
    }

    /// 当前日历视图（整月或某一天）合并后的真实条目数（影视 + 点播）。
    var contentCount: Int {
        baseArchive.count
    }

    private func syntheticCategoryID(_ title: String, offset: Int) -> Int {
        var hash = 5381
        for scalar in title.unicodeScalars {
            hash = (hash &* 33) &+ Int(scalar.value)
        }
        return -(10_000 + offset + abs(hash % 100_000))
    }

    private func applyFilteredFeed() {
        feed = baseArchive.filter { matchesSelectedTag($0) }
    }

    private func loadTags() async {
        guard let client else {
            tags = []
            return
        }
        let requestedScope = selectedMonthStartKey
        tags = []
        var merged: [OneTag] = []
        var seen = Set<String>()
        for model in OneContentKind.allCases.flatMap(\.modelIDs) {
            do {
                let loaded = try await client.demandTags(modelId: model, date: requestedScope)
                guard requestedScope == selectedMonthStartKey else { return }
                for tag in loaded {
                    let key = normalizedTag(tag.displayTitle)
                    guard !key.isEmpty, seen.insert(key).inserted else { continue }
                    merged.append(tag)
                }
            } catch {
                guard requestedScope == selectedMonthStartKey else { return }
                guard !isCancellation(error) else { return }
            }
        }
        tags = merged
    }

    // MARK: 详情与评论

    func detail(for article: OneArticle) async -> OneArticle {
        if let cached = detailCache[article.id] { return cached }
        guard let client else { return article }
        if article.modelId == 6 {
            let result = await detailWithLegacyFullVideo(article, client: client)
            detailCache[article.id] = result
            return result
        }
        do {
            let result = try await client.detail(id: article.id)
            detailCache[article.id] = result
            return result
        } catch {
            note(error)
            return article
        }
    }

    /// 点击详情条目的瞬间调用：合集与剧集在转场期间就静默启动，进入详情页直接命中缓存。
    func prefetchDetailDependencies(seed: OneArticle) {
        guard client != nil else { return }
        if let id = seed.seriesId, id > 0 {
            Task { [weak self] in await self?.loadSeries(id: id) }
        }
        prefetchCollection(for: seed.displayTitle)
    }

    /// 5.1 旧协议（app-version 1.6.0）下，上游新旧节点会随机分流：
    /// 命中旧节点时 `video_download` 才是完整正片，新节点只给 `preview_video`。
    /// 点播详情并发请求 3 轮（每轮 3 路），拿到 `video_download` 立即返回，
    /// 避免多数条目落到预览片。
    private func detailWithLegacyFullVideo(
        _ article: OneArticle,
        client: OneAPIClient
    ) async -> OneArticle {
        var best = article
        var bestScore = Self.videoRichness(article)
        for round in 0..<3 {
            if Task.isCancelled { break }
            let batch = await withTaskGroup(of: OneArticle?.self, returning: [OneArticle].self) { group in
                for _ in 0..<3 {
                    group.addTask {
                        do {
                            return try await client.detail(id: article.id)
                        } catch {
                            return nil
                        }
                    }
                }
                var items: [OneArticle] = []
                for await item in group {
                    if let item { items.append(item) }
                }
                return items
            }
            if batch.isEmpty {
                OneRuntimeLog.write("点播详情第 \(round + 1) 轮全部请求失败 article=\(article.id)")
                continue
            }
            if let full = batch.first(where: { Self.hasFullVideoDownload($0) }) {
                OneRuntimeLog.write("点播详情命中完整正片 article=\(article.id) round=\(round + 1)")
                return full
            }
            for item in batch {
                let score = Self.videoRichness(item)
                if score > bestScore {
                    best = item
                    bestScore = score
                }
            }
            OneRuntimeLog.write("点播详情本轮未命中完整正片 article=\(article.id) round=\(round + 1)")
        }
        if best.id == article.id && bestScore == Self.videoRichness(article) {
            do {
                return try await client.detail(id: article.id)
            } catch {
                note(error)
                return article
            }
        }
        return best
    }

    private static func hasFullVideoDownload(_ article: OneArticle) -> Bool {
        guard let value = article.videoDownload?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return false }
        return !value.lowercased().contains(OneArticle.placeholderVideoFile)
    }

    private static func videoRichness(_ article: OneArticle) -> Int {
        let values: [String?] = [
            article.videoDownload,
            article.videoFile,
            article.previewVideo,
            article.videoHls,
            article.videoHlsH265,
            article.video
        ]
        let count = values.reduce(0) { partial, value in
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty { return partial }
            if trimmed.lowercased().contains(OneArticle.placeholderVideoFile) { return partial }
            return partial + 1
        }
        return count + (hasFullVideoDownload(article) ? 10 : 0)
    }

    // MARK: 合集缓存（点按即预取，首屏即显示）

    func collectionKey(for title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func cachedCollection(for title: String) -> [OneArticle]? {
        let key = collectionKey(for: title)
        guard let cached = collectionCache[key], !cached.isEmpty else { return nil }
        return cached
    }

    /// 合集全时间线搜索缓存：第一页一到就发布，详情页合集区不再等所有分页结束。
    func prefetchCollection(for title: String, limit: Int = 80) {
        let key = collectionKey(for: title)
        guard !key.isEmpty, client != nil else { return }
        if let cached = collectionCache[key], !cached.isEmpty { return }
        if collectionInflight[key] != nil { return }
        _ = startCollectionLoad(title: title, key: key, limit: limit)
    }

    func loadCollection(for title: String, limit: Int = 80) async -> [OneArticle] {
        let key = collectionKey(for: title)
        guard !key.isEmpty else { return [] }
        if let cached = collectionCache[key], !cached.isEmpty { return cached }
        if let inflight = collectionInflight[key] {
            await inflight.value
            return collectionCache[key] ?? []
        }
        guard client != nil else { return [] }
        let task = startCollectionLoad(title: title, key: key, limit: limit)
        await task.value
        return collectionCache[key] ?? []
    }

    private func startCollectionLoad(title: String, key: String, limit: Int) -> Task<Void, Never> {
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.buildCollection(title: title, key: key, limit: limit)
            self.collectionInflight[key] = nil
        }
        collectionInflight[key] = task
        return task
    }

    private func buildCollection(title: String, key: String, limit: Int) async {
        guard let client else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        var results: [OneArticle] = []
        var seen = Set<Int>()

        func append(_ batch: [OneArticle]) -> Bool {
            var added = false
            for item in batch where seen.insert(item.id).inserted {
                results.append(item)
                added = true
                if results.count >= limit { break }
            }
            return added
        }

        pageLoop: for page in 1...6 {
            if Task.isCancelled { return }
            do {
                let batch = try await client.search(
                    keyword: trimmed,
                    modelId: 0,
                    page: page,
                    size: 24
                )
                if batch.isEmpty { break pageLoop }
                if append(batch) {
                    collectionCache[key] = results
                }
                if batch.count < 24 || results.count >= limit { break pageLoop }
            } catch {
                guard !isCancellation(error) else { return }
                OneRuntimeLog.write("合集搜索失败 keyword=\(trimmed) page=\(page) error=\(error.localizedDescription)")
                break pageLoop
            }
        }

        // 标题过长/含特殊标点时首轮不足两条，再用前 6 个字符补拉一次。
        if results.count < 2, trimmed.count > 6, !Task.isCancelled {
            let fallback = String(trimmed.prefix(6)).trimmingCharacters(in: .whitespacesAndNewlines)
            if fallback != trimmed, !fallback.isEmpty {
                for page in 1...3 {
                    if Task.isCancelled { return }
                    do {
                        let batch = try await client.search(keyword: fallback, modelId: 0, page: page, size: 24)
                        if batch.isEmpty { break }
                        let before = results.count
                        _ = append(batch)
                        if results.count != before {
                            collectionCache[key] = results
                        }
                        if batch.count < 24 || results.count >= limit { break }
                    } catch {
                        break
                    }
                }
            }
        }
        collectionCache[key] = results
        OneRuntimeLog.write("合集全时间线搜索 keyword=\(trimmed) count=\(results.count)")
    }

    /// 合集需要跨全部时间线，而不是只看当前月份；按标题搜索，翻页到上限。
    func searchArticles(keyword: String, limit: Int = 80) async -> [OneArticle] {
        guard let client else { return [] }
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var results: [OneArticle] = []
        var seen = Set<Int>()
        var page = 1
        while results.count < limit, page <= 6, !Task.isCancelled {
            do {
                let batch = try await client.search(
                    keyword: trimmed,
                    modelId: 0,
                    page: page,
                    size: 24
                )
                if batch.isEmpty { break }
                for item in batch where seen.insert(item.id).inserted {
                    results.append(item)
                    if results.count >= limit { break }
                }
                if batch.count < 24 { break }
                page += 1
            } catch {
                guard !isCancellation(error) else { return results }
                // 合集是详情页增强项，失败只记日志，不把搜索错误顶到全局横幅。
                OneRuntimeLog.write("合集搜索失败 keyword=\(trimmed) page=\(page) error=\(error.localizedDescription)")
                break
            }
        }
        return results
    }

    /// 专区：跨全部时间线搜索关键词（LTX / FC2），不限制当前月份。
    /// 上游搜索不区分大小写，同一请求即可覆盖大小写写法；
    /// 单页 24 条、总量可达 100+ 页，旧实现串行只翻 80 页导致内容缺失，
    /// 这里以 8 路并发窗口翻到空页/短页为止，每页带退避重试并二次补拉失败页。
    func zoneArticles(
        keyword: String,
        force: Bool = false,
        onPartial: (([OneArticle]) -> Void)? = nil
    ) async throws -> [OneArticle] {
        let normalized = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return [] }
        if !force, let cached = zoneCache[normalized], !cached.isEmpty { return cached }
        if !force, let disk = OneFeedSnapshotStore.loadZone(keyword: normalized) {
            zoneCache[normalized] = disk
            return disk
        }
        if !force, let inflight = zoneInflight[normalized] { return try await inflight.value }

        guard let client else {
            throw OneError.decoding("内容配置尚未就绪，请稍后重试")
        }
        let archivedFallback = monthArchive.filter { Self.matchesZoneKeyword($0, keyword: normalized) }
        let task = Task { [weak self] () throws -> [OneArticle] in
            guard let self else { return [] }
            let pageSize = 24
            let maxPages = 320
            let windowSize = 4
            var collected: [OneArticle] = []
            var seen = Set<Int>()
            var hadSuccess = false
            var firstFailure: String?
            var failedPages: [Int] = []
            var nextPage = 1
            var endPage: Int?
            var rawCount = 0
            var droppedCount = 0
            var lastPartialCount = 0

            func sorted(_ items: [OneArticle]) -> [OneArticle] {
                items.sorted { lhs, rhs in
                    let left = lhs.publishedAt ?? ""
                    let right = rhs.publishedAt ?? ""
                    if left != right { return left > right }
                    return lhs.id > rhs.id
                }
            }

            func append(_ batch: [OneArticle]) {
                for item in batch {
                    rawCount += 1
                    guard Self.matchesZoneKeyword(item, keyword: normalized) else {
                        droppedCount += 1
                        continue
                    }
                    if seen.insert(item.id).inserted {
                        collected.append(item)
                    }
                }
            }

            while nextPage <= maxPages, endPage == nil, !Task.isCancelled {
                let upper = min(nextPage + windowSize - 1, maxPages)
                let pages = Array(nextPage...upper)
                let results = await withTaskGroup(of: (page: Int, batch: [OneArticle]?, failure: String?).self) { group in
                    for page in pages {
                        group.addTask {
                            var lastError: Error?
                            for attempt in 0..<3 {
                                if Task.isCancelled { return (page, nil, "cancelled") }
                                do {
                                    let batch = try await client.search(
                                        keyword: normalized,
                                        modelId: 0,
                                        page: page,
                                        size: pageSize
                                    )
                                    return (page, batch, nil)
                                } catch {
                                    lastError = error
                                    let ns = error as NSError
                                    if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled {
                                        return (page, nil, "cancelled")
                                    }
                                    try? await Task.sleep(nanoseconds: UInt64(220_000_000 * (attempt + 1)))
                                }
                            }
                            return (page, nil, lastError?.localizedDescription ?? "搜索失败")
                        }
                    }
                    var map: [Int: (batch: [OneArticle]?, failure: String?)] = [:]
                    for await item in group {
                        map[item.page] = (item.batch, item.failure)
                    }
                    return map
                }

                for page in pages {
                    if let stop = endPage, page > stop { break }
                    guard let result = results[page] else { continue }
                    if let batch = result.batch {
                        hadSuccess = true
                        if batch.isEmpty {
                            endPage = page
                            break
                        }
                        append(batch)
                        if batch.count < pageSize {
                            endPage = page + 1
                            break
                        }
                    } else {
                        failedPages.append(page)
                        if firstFailure == nil { firstFailure = result.failure }
                    }
                }
                if let stop = endPage {
                    nextPage = stop
                } else {
                    nextPage = upper + 1
                }
                // 第一批窗口返回后立刻发布首屏瀑布流，后续页继续在后台补齐，不再整段加载完才显示。
                if collected.count != lastPartialCount {
                    let delta = collected.count - lastPartialCount
                    if lastPartialCount == 0 || delta >= 48 || endPage != nil {
                        lastPartialCount = collected.count
                        onPartial?(sorted(collected))
                    }
                }
            }

            // 失败页二次补拉：最多两轮，每轮 6 路并发，避免单页瞬断造成整段缺失。
            var pending = failedPages.filter { page in
                guard let endPage else { return true }
                return page < endPage
            }
            for round in 0..<2 where !pending.isEmpty && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(300_000_000 * (round + 1)))
                let retryPages = pending
                let retryResults = await withTaskGroup(of: (page: Int, batch: [OneArticle]?).self) { group in
                    for chunkStart in stride(from: 0, to: retryPages.count, by: 6) {
                        let chunk = Array(retryPages[chunkStart..<min(chunkStart + 6, retryPages.count)])
                        for page in chunk {
                            group.addTask {
                                for attempt in 0..<2 {
                                    if Task.isCancelled { return (page, nil) }
                                    if let batch = try? await client.search(keyword: normalized, modelId: 0, page: page, size: pageSize) {
                                        return (page, batch)
                                    }
                                    try? await Task.sleep(nanoseconds: UInt64(240_000_000 * (attempt + 1)))
                                }
                                return (page, nil)
                            }
                        }
                    }
                    var map: [Int: [OneArticle]] = [:]
                    for await item in group {
                        if let batch = item.batch { map[item.page] = batch }
                    }
                    return map
                }
                var stillFailed: [Int] = []
                for page in pending {
                    if let batch = retryResults[page] {
                        hadSuccess = true
                        append(batch)
                    } else {
                        stillFailed.append(page)
                    }
                }
                pending = stillFailed
            }

            if Task.isCancelled { throw CancellationError() }
            if collected.isEmpty, !archivedFallback.isEmpty {
                OneRuntimeLog.write("专区关键词=\(normalized) 远端无结果，使用本地整月归档 \(archivedFallback.count) 条")
                self.zoneCache[normalized] = archivedFallback
                OneFeedSnapshotStore.saveZone(keyword: normalized, articles: archivedFallback)
                return archivedFallback
            }
            if collected.isEmpty, !hadSuccess {
                throw OneError.transport(firstFailure ?? "搜索失败")
            }
            if !pending.isEmpty {
                OneRuntimeLog.write("专区搜索关键词=\(normalized) 有 \(pending.count) 页仍未取到 pages=\(pending.sorted()) 已取=\(collected.count)")
            }
            collected = sorted(collected)
            OneRuntimeLog.write("专区搜索关键词=\(normalized) 完成 raw=\(rawCount) 匹配=\(collected.count) 过滤=\(droppedCount) 失败页=\(pending.count)")
            self.zoneCache[normalized] = collected
            OneFeedSnapshotStore.saveZone(keyword: normalized, articles: collected)
            return collected
        }
        zoneInflight[normalized] = task
        defer { zoneInflight[normalized] = nil }
        return try await task.value
    }

    nonisolated private static func matchesZoneKeyword(_ article: OneArticle, keyword: String) -> Bool {
        let needle = keyword.lowercased()
        var fields: [String] = [
            article.title ?? "",
            article.description ?? "",
            article.author ?? "",
            article.videoFile ?? "",
            article.previewVideo ?? "",
        ]
        fields.append(contentsOf: article.allTags)
        return fields.contains { $0.lowercased().contains(needle) }
    }

    func seriesList() async -> [OneSeries] {
        guard let client else { return [] }
        do { return try await client.seriesList() }
        catch { note(error); return [] }
    }

    func loadComments(articleId: Int) async {
        guard let client, !commentsLoading else { return }
        commentsLoading = true
        commentsPage = 1
        defer { commentsLoading = false }
        do {
            let page = try await client.comments(articleId: articleId, page: commentsPage)
            comments = page
            commentsHasMore = page.count >= 20
            if commentsHasMore { commentsPage += 1 }
        } catch {
            guard !isCancellation(error) else { return }
            comments = []
            commentsHasMore = false
            note(error)
        }
    }

    func loadMoreComments(articleId: Int) async {
        guard let client, !commentsLoading, commentsHasMore else { return }
        commentsLoading = true
        defer { commentsLoading = false }
        do {
            let page = try await client.comments(articleId: articleId, page: commentsPage)
            let existing = Set(comments.map(\.id))
            comments.append(contentsOf: page.filter { !existing.contains($0.id) })
            commentsHasMore = page.count >= 20
            if commentsHasMore { commentsPage += 1 }
        } catch {
            note(error)
        }
    }

    func loadSeries(id: Int) async {
        if let cached = seriesDetailCache[id] {
            seriesDetail = cached
            return
        }
        if let inflight = seriesDetailInflight[id] {
            if let value = await inflight.value {
                seriesDetailCache[id] = value
                seriesDetail = value
            }
            return
        }
        guard let client else { return }
        let api = client
        let task = Task<OneSeriesDetail?, Never> { try? await api.seriesDetail(id: id) }
        seriesDetailInflight[id] = task
        let value = await task.value
        seriesDetailInflight[id] = nil
        if let value {
            seriesDetailCache[id] = value
            seriesDetail = value
        } else {
            seriesDetail = nil
        }
    }

    // MARK: 账号

    private func adopt(_ user: OneUser) {
        session.user = user
        if let token = user.token, !token.isEmpty {
            session.token = token
        }
        if let key = user.userKey {
            session.userKey = key
        }
        client?.update(session: session)
    }

    func login(mobile: String, password: String) async -> Bool {
        guard let client else { return false }
        guard !mobile.isEmpty, !password.isEmpty else {
            loginMessage = "手机号和密码都要填。"
            return false
        }

        isLoggingIn = true
        loginMessage = nil
        defer { isLoggingIn = false }

        do {
            let result = try await client.login(mobile: mobile, password: password)
            if let user = result.data {
                adopt(user)
            }

            let refreshed = try await client.bootstrap()
            apply(refreshed)

            if self.user?.isGuest == true {
                loginMessage = result.message ?? "登录请求已提交，但服务端仍返回游客身份。"
                return false
            }
            loginMessage = "登录成功"
            await load(reset: true)
            return true
        } catch {
            loginMessage = error.localizedDescription
            return false
        }
    }

    func logout() async {
        guard let client else { return }
        isLoggingIn = true
        defer { isLoggingIn = false }
        _ = try? await client.logout()

        session = .fresh()
        user = nil
        OneSessionStore.clear()
        client.update(session: session)
        await bootstrap()
        await load(reset: true)
        loginMessage = "已退出，当前是游客身份。"
    }

    /// 生成新的游客身份：清空 Keychain / UserDefaults，换 uuid，重新 bootstrap。
    /// 原 App 的“切换游客账号”就是这个链路，不是简单把 user 置空。
    func switchGuest() async {
        guard let client else { return }
        isLoggingIn = true
        loginMessage = nil
        defer { isLoggingIn = false }

        _ = try? await client.logout()
        session = .fresh()
        user = nil
        OneSessionStore.clear()
        client.update(session: session)
        await bootstrap()
        await load(reset: true)
        loginMessage = "已切换为新的游客账号。"
    }

    var isGuest: Bool {
        user?.isGuest ?? true
    }

    var accountTitle: String {
        guard let user else { return "游客" }
        return "\(user.displayName) \(user.id)"
    }

    var accountSubtitle: String {
        guard let user else { return "未连接" }
        if user.isGuest { return "游客" }
        if (user.vipLevel ?? 0) > 0 || !(user.vipExpiry ?? "").isEmpty {
            return "已登录 · VIP"
        }
        return "已登录 · 普通账号"
    }

    var lineHosts: [URL] {
        client?.currentConfig().videoHosts ?? config.videoHosts
    }

    /// 上游 media.preferHLS；没有显式配置时保持 MP4 优先，HLS 作为兜底。
    /// filePlay=false 表示不允许文件直链，直接优先 HLS。
    var preferHLS: Bool {
        guard let media = config.media else { return false }
        if media.hlsEnabled == false || media.hls == false { return false }
        if media.filePlay == false { return true }
        return media.effectivePreferHLS
    }

    // MARK: 地址

    func imageURL(_ path: String?) -> URL? {
        client?.absoluteURL(path: path, hosts: config.imageHosts)
    }

    func imageURLs(_ path: String?) -> [URL] {
        let resolved = client?.absoluteURLs(path: path, hosts: config.imageHosts) ?? []
        return resolved.isEmpty ? Self.absoluteURLs(path: path, hosts: config.imageHosts) : resolved
    }

    /// 去掉 `_thumbnail` 后的原图地址优先；没有变化时只保留原地址。
    private static func originalThenThumbnail(_ path: String) -> [String] {
        let value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return [] }
        let original = value.replacingOccurrences(
            of: #"_thumbnail(\.[A-Za-z0-9]+)(?=$|[?#])"#,
            with: "$1",
            options: .regularExpression
        )
        if original != value { return [original, value] }
        return [value]
    }

    /// 封面字段可能是 thumb / thumbnail / video_cover 的任意组合，按候选顺序去重后一起加载。
    /// 上游会先把 `_thumbnail` 去掉取原图，失败后才退回缩略图；这里保持同样的回退顺序。
    func imageURLs(for article: OneArticle) -> [URL] {
        var paths: [String] = []
        for candidate in article.coverCandidates {
            for value in Self.originalThenThumbnail(candidate) where !paths.contains(value) {
                paths.append(value)
            }
        }
        let perPath = paths.map { imageURLs($0) }
        guard let longest = perPath.map(\.count).max(), longest > 0 else { return [] }
        var result: [URL] = []
        // 按“第 1 个域名 × 各封面字段 → 第 2 个域名 × 各封面字段”交错，
        // 第一批请求就能同时覆盖 thumb / thumbnail，避免某个字段 404 时白等五台域名。
        for index in 0..<longest {
            for urls in perPath where index < urls.count {
                let url = urls[index]
                if !result.contains(url) { result.append(url) }
            }
        }
        return result
    }

    func avatarURL(_ path: String?) -> URL? {
        client?.absoluteURL(path: path, hosts: config.imageHosts) ?? Self.absoluteURLs(path: path, hosts: config.imageHosts).first
    }

    func videoURL(for article: OneArticle) -> URL? {
        playbackPlan(for: article).preferredMP4
    }

    func videoURL(for article: OneArticle, lineIndex: Int?) -> URL? {
        playbackPlan(for: article, lineIndex: lineIndex).preferredMP4
    }

    func hlsURL(for article: OneArticle) -> URL? {
        playbackPlan(for: article).preferredHLS
    }

    /// hlsPreferH264 默认 true；只有显式关闭时才优先 H.265 变体。
    private func preferredHLSPath(for article: OneArticle) -> String? {
        let preferH264 = config.media?.hlsPreferH264 ?? true
        if !preferH264, let h265 = article.videoHlsH265?.trimmingCharacters(in: .whitespacesAndNewlines), !h265.isEmpty {
            return h265
        }
        return article.hlsPath
    }

    /// MP4 先按线路顺序全部列出，HLS 再兜底；播放器失败时自行换下一条。
    func playbackPlan(for article: OneArticle, lineIndex: Int? = nil) -> OnePlaybackPlan {
        var videoHosts = config.videoHosts
        if let lineIndex, videoHosts.indices.contains(lineIndex) {
            videoHosts = [videoHosts[lineIndex]]
        }
        // 每个视频字段都展开为同一组线路；`video_download` 是完整正片，
        // `video_file` 只是备用，`preview_video` 是最后兜底。旧实现只展开第一条字段，
        // 一旦该字段在当前 CDN 上 404，整条内容就没有可播地址。
        var mp4: [URL] = []
        var seenMP4 = Set<String>()
        for path in article.directVideoPaths {
            let urls = client?.absoluteURLs(path: path, hosts: videoHosts)
                ?? Self.absoluteURLs(path: path, hosts: videoHosts)
            for url in urls where seenMP4.insert(url.absoluteString).inserted {
                mp4.append(url)
            }
        }
        let hlsPath = preferredHLSPath(for: article)
        let hls = client?.absoluteURLs(path: hlsPath, hosts: config.hlsHosts)
            ?? Self.absoluteURLs(path: hlsPath, hosts: config.hlsHosts)
        // 5.1 playbackHTTPHeaderFields：媒体 CDN 只认这组基础头。
        // Referer 用当前 API 源站根地址；不把账号 token 带到媒体域。
        let referer = (config.hosts.first?.absoluteString ?? "https://api.em1oifd0.com")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"
        let headers = [
            "User-Agent": config.userAgent,
            "Accept": "*/*",
            "Referer": referer
        ]
        return OnePlaybackPlan(
            mp4URLs: mp4,
            hlsURLs: hls,
            hlsKey: config.crypto?.hlsKey,
            headers: headers
        )
    }

    private static func absoluteURLs(path: String?, hosts: [URL]) -> [URL] {
        guard let raw = path?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return []
        }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return [URL(string: raw)].compactMap { $0 }
        }
        var result: [URL] = []
        for host in hosts {
            let base = host.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let suffix = raw.hasPrefix("/") ? raw : "/" + raw
            if let url = URL(string: base + suffix), !result.contains(url) {
                result.append(url)
            } else if let encoded = suffix.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                      let url = URL(string: base + encoded), !result.contains(url) {
                result.append(url)
            }
        }
        return result
    }

    func countText(_ value: Int?) -> String {
        guard let value, value > 0 else { return "0" }
        if value >= 100_000_000 {
            return String(format: "%.1f亿", Double(value) / 100_000_000)
        }
        if value >= 10_000 {
            return String(format: "%.1f万", Double(value) / 10_000)
        }
        return String(value)
    }

    func clearError() {
        errorText = nil
    }

    func clearLoginMessage() {
        loginMessage = nil
    }
}