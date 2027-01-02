import Foundation
import MOMSecurity
import MOMDesign

/// LTX 全量目录存储（种子 + 持久目录 + 自动对账）：
/// 1. App 内置 `Resources/LTXCatalog.json` 仅作为首次安装、断网或持久缓存损坏时的兜底种子；
/// 2. 运行期目录写入 `Application Support/MOMData/LTX/catalog.json` 稳定路径，不随版本号/构建号/源码哈希清理；
/// 3. 每次进入 LTX 专区或冷启动首次进入立即检查远端更新：未过门走公开 sitemap + 首页 SSR + 新增/滚动校验详情 SSR；
///    已过门优先走加密 `/api/items` 分页做权威全量对账（2 分钟内首页 snapshot/total/updated_at 相同才跳过后续分页），失败自动回退公开通道；
/// 4. 合并优先级 `内置种子 < 持久目录 < 最新远端数据`；已有条目按字段级规则更新并保留历史可用直链；
///    下架条目仅在权威全量或 sitemap 数量达到安全阈值时从活动目录移除；同步失败保留上次缓存；
/// 5. 请求遵循项目 http-proxies.json / MOM_HTTP_PROXIES 代理配置，支持 429 冷却、并发 24 错峰抓取。
@MainActor
public final class LTXCatalogStore: ObservableObject {
    public static let shared = LTXCatalogStore()

    @Published public private(set) var items: [LTXItem] = []
    @Published public private(set) var total: Int = 0
    @Published public private(set) var isSyncing: Bool = false
    @Published public private(set) var syncSummary: String = ""
    @Published public private(set) var lastSyncAt: Date?
    @Published public private(set) var syncGeneration: Int = 0

    private let baseURL = "https://ltxlib.dpdns.org"
    private static let lastSyncKey = "mom.ltx.lastCatalogSyncAt"
    private static let detailConcurrency = 24
    private static let remotePageSize = 200
    private static let automaticCoalesceInterval: TimeInterval = 12
    private static let automaticRevalidateBatch = 12
    private static let manualRevalidateBatch = 32
    private static let requestSpacing: TimeInterval = 0.12

    private var itemsByCode: [String: LTXItem] = [:]
    private var searchTextByCode: [String: String] = [:]
    private var meta = LTXCatalogMeta()
    private var didLoad = false
    private var usingCatalogOverride = false
    private var loadTask: Task<LTXDiskLoadResult, Never>?
    private let saveQueue = DispatchQueue(label: "com.hzs.mom.ltx.catalog.save", qos: .utility)
    private var session: URLSession?
    private var rateLimitUntil: Date?
    private var nextRequestSlot: Date = .distantPast
    private var activeSyncTask: Task<Void, Never>?
    private var activeSyncToken: UUID?
    private var lastAutomaticCheckAt: Date?

    private init() {
        if let stamp = UserDefaults.standard.object(forKey: Self.lastSyncKey) as? TimeInterval, stamp > 0 {
            lastSyncAt = Date(timeIntervalSince1970: stamp)
        }
    }

    // MARK: - 路径

    /// 跨版本稳定目录：`Application Support/MOMData/LTX/catalog.json`。
    private nonisolated static func cacheURL() -> URL {
        MOMCacheNamespace.persistentDataFile("catalog.json", in: "LTX")
    }

    private nonisolated static func bundledURL() -> URL? {
        if let url = Bundle.main.url(forResource: "LTXCatalog", withExtension: "json") {
            return url
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let candidates = [
            cwd.appendingPathComponent("Resources/LTXCatalog.json"),
            cwd.appendingPathComponent("MOM/Resources/LTXCatalog.json")
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// 兼容旧版版本化缓存与固定路径缓存：稳定文件不存在/损坏时读取最新一份旧 merged 文件。
    private nonisolated static func newestLegacyCacheURL() -> URL? {
        let fm = FileManager.default
        let support = MOMCacheNamespace.applicationSupportRoot
        var candidates: [URL] = []
        let fixed = support.appendingPathComponent("MOM/LTXCatalog-merged.json")
        if fm.fileExists(atPath: fixed.path) { candidates.append(fixed) }
        let container = support.appendingPathComponent("MOMCache", isDirectory: true)
        if let children = try? fm.contentsOfDirectory(at: container, includingPropertiesForKeys: nil) {
            for child in children {
                let candidate = child
                    .appendingPathComponent("LTX", isDirectory: true)
                    .appendingPathComponent("LTXCatalog-merged.json")
                if fm.fileExists(atPath: candidate.path) { candidates.append(candidate) }
            }
        }
        return candidates.max { lhs, rhs in
            let ldate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rdate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return ldate < rdate
        }
    }

    public var catalogPath: String { Self.cacheURL().path }

    // MARK: - 读取

    /// 触发后台解码内置种子/持久目录并合并排序；主线程不再同步解析 7MB JSON。
    /// 页面/服务层需要立即拿到数据时使用 `loadIfNeededAsync()`；导出等同步入口使用 `loadFromDisk()` 兜底。
    public func loadIfNeeded() {
        guard !didLoad, loadTask == nil else { return }
        loadTask = Task.detached(priority: .userInitiated) {
            Self.buildDiskState()
        }
    }

    /// 等待后台目录加载完成后在主线程一次性应用，避免首次进入/冷启动卡主线程。
    public func loadIfNeededAsync() async {
        if didLoad { return }
        loadIfNeeded()
        guard let task = loadTask else { return }
        let result = await task.value
        if !didLoad {
            applyLoadedState(result)
        }
        loadTask = nil
    }

    /// 同步加载入口：仅在已经加载或无法等待的同步调用点（如导出起点）兜底使用。
    @discardableResult
    public func loadFromDisk() -> Int {
        if didLoad { return items.count }
        let result = Self.buildDiskState()
        applyLoadedState(result)
        loadTask = nil
        return items.count
    }

    private struct LTXDiskLoadResult: @unchecked Sendable {
        let merged: [String: LTXItem]
        let ordered: [LTXItem]
        let searchText: [String: String]
        let meta: LTXCatalogMeta
        let migratedLegacy: Bool
        let usingOverride: Bool
    }

    private nonisolated static func buildDiskState() -> LTXDiskLoadResult {
        let fm = FileManager.default
        var seedItems: LTXCatalogFile?
        var cachedFile: LTXCatalogFile?
        var migratedLegacy = false
        var usingCatalogOverride = false

        if let override = ProcessInfo.processInfo.environment["MOM_LTX_CATALOG_OVERRIDE"],
           !override.isEmpty,
           fm.fileExists(atPath: override),
           let file = decodeCatalog(at: URL(fileURLWithPath: override)) {
            usingCatalogOverride = true
            cachedFile = file
        } else {
            if let bundledData = bundledCatalogData(), let base = decodeCatalog(data: bundledData) {
                seedItems = base
            }
            let stable = cacheURL()
            if fm.fileExists(atPath: stable.path), let file = decodeCatalog(at: stable) {
                cachedFile = file
            } else if let legacyURL = newestLegacyCacheURL(), let file = decodeCatalog(at: legacyURL) {
                cachedFile = file
                migratedLegacy = true
            }
        }

        var layers: [[LTXItem]] = []
        // 先种子、后持久目录：持久目录是最新远端数据，必须覆盖随包旧快照；种子只补持久目录缺失字段。
        if let seedItems { layers.append(seedItems.items) }
        if let cachedFile { layers.append(cachedFile.items) }

        guard !layers.isEmpty else {
            return LTXDiskLoadResult(
                merged: [:],
                ordered: [],
                searchText: [:],
                meta: LTXCatalogMeta(),
                migratedLegacy: migratedLegacy,
                usingOverride: usingCatalogOverride
            )
        }

        let combined = LTXCatalogCodec.mergeLayers(layers)
        var nextMeta: LTXCatalogMeta
        if let cachedFile {
            nextMeta = LTXCatalogMeta(
                remoteTotal: cachedFile.remoteTotal ?? 0,
                remoteSnapshot: cachedFile.remoteSnapshot ?? "",
                remoteUpdatedAt: cachedFile.remoteUpdatedAt ?? 0,
                apiFullSyncAt: cachedFile.apiFullSyncAt ?? 0,
                checkedAt: cachedFile.checkedAt ?? [:]
            )
            nextMeta.checkedAt = nextMeta.checkedAt.filter { combined[$0.key] != nil }
        } else {
            nextMeta = LTXCatalogMeta()
        }
        let ordered = LTXCatalogCodec.ordered(combined)
        var searchText: [String: String] = [:]
        searchText.reserveCapacity(ordered.count)
        for item in ordered {
            searchText[item.code] = Self.makeSearchText(item)
        }
        return LTXDiskLoadResult(
            merged: combined,
            ordered: ordered,
            searchText: searchText,
            meta: nextMeta,
            migratedLegacy: migratedLegacy,
            usingOverride: usingCatalogOverride
        )
    }

    private nonisolated static func makeSearchText(_ item: LTXItem) -> String {
        ([item.code, item.title, item.titleZh, item.maker] + item.actors + item.genres)
            .joined(separator: " ")
            .lowercased()
    }

    private func applyLoadedState(_ result: LTXDiskLoadResult) {
        didLoad = true
        usingCatalogOverride = result.usingOverride
        itemsByCode = result.merged
        searchTextByCode = result.searchText
        meta = result.meta
        items = result.ordered
        total = result.ordered.count
        if result.migratedLegacy, !usingCatalogOverride {
            saveCache()
            MOMRuntimeLog.log("[LTX] 已从旧版缓存迁移到稳定目录 path=\(Self.cacheURL().path) 条数=\(total)")
        }
    }

    private nonisolated static func bundledCatalogData() -> Data? {
        if let secure = MOMResourceVault.data("data/LTXCatalog"), !secure.isEmpty {
            return secure
        }
        guard let url = bundledURL() else { return nil }
        return try? Data(contentsOf: url)
    }

    private nonisolated static func decodeCatalog(at url: URL) -> LTXCatalogFile? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decodeCatalog(data: data)
    }

    private nonisolated static func decodeCatalog(data: Data) -> LTXCatalogFile? {
        guard !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(LTXCatalogFile.self, from: data)
    }

    private func applyMerged(_ merged: [String: LTXItem]) {
        let previous = itemsByCode
        let ordered = LTXCatalogCodec.ordered(merged)
        itemsByCode = merged
        items = ordered
        total = ordered.count
        // 新增、字段有变化或已被移除的条目同步更新检索文本，避免缓存命中旧标题/演员导致搜不到。
        searchTextByCode = searchTextByCode.filter { merged[$0.key] != nil }
        for item in ordered where searchTextByCode[item.code] == nil || previous[item.code] != item {
            searchTextByCode[item.code] = Self.makeSearchText(item)
        }
    }

    /// 全量 JSON 编码 + 原子写盘移到后台串行队列，主线程只提交不可变快照。
    private func saveCache() {
        guard !usingCatalogOverride else { return }
        meta.checkedAt = meta.checkedAt.filter { itemsByCode[$0.key] != nil }
        let itemsSnapshot = items
        let metaSnapshot = meta
        let baseURL = self.baseURL
        let url = Self.cacheURL()
        saveQueue.async {
            let file = LTXCatalogFile(
                schema: 2,
                source: baseURL,
                generatedAt: ISO8601DateFormatter().string(from: Date()),
                sourceUpdatedAt: itemsSnapshot.map(\.addedAt).max() ?? 0,
                total: itemsSnapshot.count,
                linksIncluded: itemsSnapshot.filter(\.hasPlayableLink).count,
                items: itemsSnapshot,
                remoteTotal: metaSnapshot.remoteTotal,
                remoteSnapshot: metaSnapshot.remoteSnapshot,
                remoteUpdatedAt: metaSnapshot.remoteUpdatedAt,
                apiFullSyncAt: metaSnapshot.apiFullSyncAt,
                checkedAt: metaSnapshot.checkedAt
            )
            guard let data = try? JSONEncoder().encode(file) else { return }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                MOMRuntimeLog.log("[LTX] 写持久目录缓存失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 查询

    public func page(offset: Int, limit: Int) -> LTXCatalogPage {
        loadIfNeeded()
        return LTXCatalogCodec.page(items: items, offset: offset, limit: limit, snapshotPrefix: "embedded")
    }

    public func item(code: String) -> LTXItem? {
        loadIfNeeded()
        return itemsByCode[code.uppercased()] ?? itemsByCode[code]
    }

    public func search(_ query: String, limit: Int = 200) -> [LTXItem] {
        loadIfNeeded()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let tokens = trimmed.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var results: [LTXItem] = []
        results.reserveCapacity(min(limit, 200))
        for item in items {
            let haystack = searchTextByCode[item.code] ?? Self.makeSearchText(item)
            if tokens.allSatisfy({ haystack.contains($0) }) {
                results.append(item)
                if results.count >= limit { break }
            }
        }
        return results
    }

    // MARK: - 本地写回

    private func storageKey(for code: String) -> String? {
        if itemsByCode[code] != nil { return code }
        let upper = code.uppercased()
        if itemsByCode[upper] != nil { return upper }
        return itemsByCode.keys.first { $0.uppercased() == upper }
    }

    public func updateLink(code: String, link: String, linkType: String) {
        loadIfNeeded()
        guard !link.isEmpty, let key = storageKey(for: code), var item = itemsByCode[key] else { return }
        item.mergeResources([LTXResource(link: link, type: linkType)])
        itemsByCode[key] = item
        applyMerged(itemsByCode)
        saveCache()
        syncGeneration += 1
    }

    public func updateResources(code: String, resources: [LTXResource], link: String = "", linkType: String = "") {
        loadIfNeeded()
        guard let key = storageKey(for: code), var item = itemsByCode[key], !resources.isEmpty else { return }
        item.mergeResources(resources)
        if item.allResources.isEmpty, !link.isEmpty {
            item.mergeResources([LTXResource(link: link, type: linkType)])
        }
        itemsByCode[key] = item
        applyMerged(itemsByCode)
        saveCache()
        syncGeneration += 1
    }

    /// 详情页在线补链/补元数据回写：保留旧历史直链，同时更新远端新字段并记录最近校验时间。
    public func updateRemoteItem(_ incoming: LTXItem) {
        loadIfNeeded()
        guard !incoming.code.isEmpty, let key = storageKey(for: incoming.code), let old = itemsByCode[key] else { return }
        let merged = LTXCatalogCodec.mergeItem(existing: old, incoming: incoming)
        guard merged != old else { return }
        meta.checkedAt[key] = Int64(Date().timeIntervalSince1970)
        itemsByCode[key] = merged
        searchTextByCode[key] = Self.makeSearchText(merged)
        applyMerged(itemsByCode)
        saveCache()
        syncGeneration += 1
    }

    /// 整站高并发导出完成后一次性合并全部链接并只写盘一次，避免 9905 次排序与 JSON 落盘。
    public func updateResourcesBatch(_ updates: [String: [LTXResource]]) {
        loadIfNeeded()
        guard !updates.isEmpty else { return }
        var changed = false
        for (rawCode, resources) in updates where !resources.isEmpty {
            guard let key = storageKey(for: rawCode), var item = itemsByCode[key] else { continue }
            let before = item.allResources.map(\.link)
            item.mergeResources(resources)
            let after = item.allResources.map(\.link)
            guard before != after else { continue }
            itemsByCode[key] = item
            changed = true
        }
        guard changed else { return }
        applyMerged(itemsByCode)
        saveCache()
        syncGeneration += 1
    }

    // MARK: - 自动检查（每次进入 / 冷启动 / 手动刷新）

    /// `force == false`：每次进入 LTX 与冷启动都检查，仅对 12 秒内重复切页做合并防抖，不再受 12 小时节流限制。
    /// `force == true`：下拉刷新强制完整检查（已过门时强制全量分页对账，忽略 snapshot 相同跳过）。
    public func syncIfNeeded(force: Bool) async {
        await loadIfNeededAsync()
        if let existing = activeSyncTask {
            await existing.value
            if !force { return }
        }
        if isSyncing { return }
        if !force, let last = lastAutomaticCheckAt, Date().timeIntervalSince(last) < Self.automaticCoalesceInterval {
            return
        }
        let token = UUID()
        activeSyncToken = token
        let task = Task<Void, Never> { [weak self] in
            await self?.performSync(force: force)
            return ()
        }
        activeSyncTask = task
        await task.value
        if activeSyncToken == token {
            activeSyncTask = nil
            activeSyncToken = nil
        }
    }

    private func performSync(force: Bool) async {
        guard !isSyncing else { return }
        let previousSummary = syncSummary
        isSyncing = true
        syncSummary = "正在检查更新…"
        defer {
            isSyncing = false
            if !force { lastAutomaticCheckAt = Date() }
        }

        let now = Date()
        var apiFailure: String?
        if let credentials = LTXGateSession.shared.storedCredentials() {
            do {
                let result = try await performAuthoritativeAPISync(credentials: credentials, force: force, now: now)
                if result.itemsChanged { syncGeneration += 1 }
                let summary = makeSummary(outcome: result.outcome, total: total)
                finishSync(summary: summary)
                MOMRuntimeLog.log("[LTX] 加密 API 对账完成：新增=\(result.outcome.added) 更新=\(result.outcome.updated) 下架=\(result.outcome.removed) 总=\(total) snapshot=\(meta.remoteSnapshot)")
                return
            } catch {
                if isCancellation(error) {
                    syncSummary = previousSummary
                    return
                }
                apiFailure = error.localizedDescription
                MOMRuntimeLog.log("[LTX] 加密 API 对账失败，回退公开通道：\(error.localizedDescription)")
            }
        }

        do {
            let result = try await performPublicSync(force: force, now: now)
            if result.itemsChanged { syncGeneration += 1 }
            let summary = makeSummary(outcome: result.outcome, total: total)
            finishSync(summary: summary)
            MOMRuntimeLog.log("[LTX] 公开目录同步完成：新增=\(result.outcome.added) 更新=\(result.outcome.updated) 下架=\(result.outcome.removed) 未取到=\(result.outcome.failedNew) 总=\(total)")
        } catch {
            if isCancellation(error) {
                syncSummary = previousSummary
                return
            }
            let detail = [error.localizedDescription, apiFailure].compactMap { $0 }.joined(separator: "；")
            syncSummary = "同步失败，显示上次缓存（更新时间 \(lastUpdateLabel())）"
            MOMRuntimeLog.log("[LTX] 目录同步失败，保留上次缓存：\(detail)")
        }
    }

    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let ltx = error as? LTXError, case .cancelled = ltx { return true }
        return false
    }

    private func makeSummary(outcome: LTXSyncOutcome, total: Int) -> String {
        var parts: [String] = []
        if outcome.added > 0 { parts.append("新增 \(outcome.added) 条") }
        if outcome.updated > 0 { parts.append("更新 \(outcome.updated) 条") }
        if outcome.removed > 0 { parts.append("下架 \(outcome.removed) 条") }
        if outcome.failedNew > 0 { parts.append("\(outcome.failedNew) 条暂未取到") }
        guard !parts.isEmpty else { return "已是最新 · 共 \(total) 条" }
        parts.append("共 \(total) 条")
        return parts.joined(separator: " · ")
    }

    private func finishSync(summary: String) {
        let now = Date()
        lastSyncAt = now
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastSyncKey)
        syncSummary = summary
    }

    private func lastUpdateLabel() -> String {
        guard let date = lastSyncAt else { return "内置目录" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    // MARK: - 已过门通道：/api/items 分页权威全量对账

    private func performAuthoritativeAPISync(
        credentials: LTXGateCredentials,
        force: Bool,
        now: Date
    ) async throws -> (outcome: LTXSyncOutcome, itemsChanged: Bool) {
        let client = LTXClient(cookieHeader: credentials.cookieHeader, userAgent: credentials.userAgent)
        let first = try await client.fetchPage(offset: 0, limit: Self.remotePageSize)
        let firstSnapshot = first.snapshot.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstUpdatedAt = first.sourceUpdatedAt

        // 短时防抖：仅当首页 snapshot、目录总数、updated_at 均未变化且距上次完整对账不足 2 分钟时跳过剩余分页。
        // 超过窗口一律分页权威对账，避免页级 snapshot 未覆盖旧条目元数据更新。
        let apiSkipWindow: TimeInterval = 120
        let elapsedSinceFullSync = now.timeIntervalSince1970 - meta.apiFullSyncAt
        if !force,
           !firstSnapshot.isEmpty,
           firstUpdatedAt > 0,
           firstSnapshot == meta.remoteSnapshot,
           firstUpdatedAt == meta.remoteUpdatedAt,
           first.total == meta.remoteTotal,
           meta.apiFullSyncAt > 0,
           elapsedSinceFullSync >= 0,
           elapsedSinceFullSync < apiSkipWindow {
            return (LTXSyncOutcome(), false)
        }

        let total = first.total
        guard total > 0, !first.items.isEmpty else {
            throw LTXError.invalidResponse("/api/items 首页为空")
        }

        var collected: [String: LTXItem] = [:]
        collected.reserveCapacity(max(total, first.items.count))
        for item in first.items {
            collected[item.code] = LTXCatalogCodec.mergeItem(existing: collected[item.code], incoming: item)
        }
        var offset = first.offset + first.items.count
        let snapshot = firstSnapshot
        var pageCount = 1
        let maxPages = max(16, (total / max(Self.remotePageSize, 1)) + 12)

        while offset < total {
            if Task.isCancelled { throw CancellationError() }
            guard pageCount < maxPages else {
                throw LTXError.invalidResponse("/api/items 分页超过上限 total=\(total) offset=\(offset)")
            }
            let page = try await client.fetchPage(offset: offset, limit: Self.remotePageSize)
            guard !page.items.isEmpty else {
                throw LTXError.invalidResponse("/api/items 分页提前为空 offset=\(offset)")
            }
            for item in page.items {
                collected[item.code] = LTXCatalogCodec.mergeItem(existing: collected[item.code], incoming: item)
            }
            let nextOffset = page.offset + page.items.count
            guard nextOffset > offset else {
                throw LTXError.invalidResponse("/api/items 分页无进展 offset=\(offset)")
            }
            offset = nextOffset
            pageCount += 1
            syncSummary = "正在同步云端目录 \(min(offset, total))/\(total)…"
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        guard offset >= total else {
            throw LTXError.invalidResponse("/api/items 未取完 total=\(total) offset=\(offset)")
        }
        guard collected.count >= Int(Double(total) * 0.95) else {
            throw LTXError.invalidResponse("/api/items 数据不完整 \(collected.count)/\(total)")
        }

        let authoritative = Set(collected.keys)
        let outcomeRaw = LTXCatalogCodec.reconcile(
            existing: itemsByCode,
            incoming: Array(collected.values),
            authoritativeCodes: authoritative
        )
        let outcome = LTXSyncOutcome(
            added: outcomeRaw.added,
            updated: outcomeRaw.updated,
            removed: outcomeRaw.removed,
            failedNew: 0
        )

        var metaChanged = false
        if meta.remoteTotal != total { meta.remoteTotal = total; metaChanged = true }
        if meta.remoteSnapshot != snapshot { meta.remoteSnapshot = snapshot; metaChanged = true }
        if meta.remoteUpdatedAt != firstUpdatedAt { meta.remoteUpdatedAt = firstUpdatedAt; metaChanged = true }
        if meta.apiFullSyncAt != now.timeIntervalSince1970 {
            meta.apiFullSyncAt = now.timeIntervalSince1970
            metaChanged = true
        }
        let stamp = Int64(now.timeIntervalSince1970)
        var nextChecked = meta.checkedAt.filter { authoritative.contains($0.key) }
        for code in authoritative { nextChecked[code] = stamp }
        if nextChecked != meta.checkedAt { meta.checkedAt = nextChecked; metaChanged = true }

        if outcomeRaw.hasChanges {
            applyMerged(outcomeRaw.merged)
        }
        if outcomeRaw.hasChanges || metaChanged {
            saveCache()
        }
        return (outcome, outcomeRaw.hasChanges)
    }

    // MARK: - 未过门通道：sitemap + 首页 SSR + 新增/滚动详情 SSR

    private func performPublicSync(
        force: Bool,
        now: Date
    ) async throws -> (outcome: LTXSyncOutcome, itemsChanged: Bool) {
        guard let sitemapURL = URL(string: "\(baseURL)/sitemap.xml"),
              let homeURL = URL(string: "\(baseURL)/") else {
            throw LTXError.network("站点地址无效")
        }
        async let sitemapTask = fetchOptionalText(url: sitemapURL, timeout: 15, attempts: 2)
        async let homeTask = fetchOptionalText(url: homeURL, timeout: 15, attempts: 2)
        let sitemapHTML = await sitemapTask
        let homeHTML = await homeTask
        if Task.isCancelled { throw CancellationError() }

        let sitemapCodes = LTXCatalogCodec.parseSitemapCodes(sitemapHTML)
        let homeCodes = LTXCatalogCodec.parseInitCodes(homeHTML)
        let homeItems = LTXCatalogCodec.parseInitItems(homeHTML)
        guard !sitemapCodes.isEmpty || !homeCodes.isEmpty else {
            throw LTXError.network("sitemap 与首页均未取到有效目录")
        }

        var discovered: [String] = []
        var seen = Set<String>()
        for code in homeCodes + sitemapCodes where seen.insert(code).inserted {
            discovered.append(code)
        }
        let known = Set(itemsByCode.keys)
        let newCodes = discovered.filter { !known.contains($0) }

        // 首页首屏已经带完整元数据，直接更新最近条目，不必为已存在条目逐条抓详情页。
        var incoming: [String: LTXItem] = [:]
        for item in homeItems {
            incoming[item.code] = LTXCatalogCodec.mergeItem(existing: incoming[item.code], incoming: item)
        }

        if !newCodes.isEmpty {
            let fetched = await fetchDetailItems(codes: newCodes, progressTitle: "正在获取新增资源")
            for item in fetched {
                incoming[item.code] = LTXCatalogCodec.mergeItem(existing: incoming[item.code], incoming: item)
            }
        }
        let failedNew = newCodes.filter { incoming[$0] == nil }.count

        let nowStamp = Int64(now.timeIntervalSince1970)
        var checked = meta.checkedAt
        for code in incoming.keys { checked[code] = nowStamp }

        // 滚动校验陈旧条目：每次自动检查最多校验一批，把已有番号的元数据更新摊平到多次打开，避免一次抓全站触发 429。
        let revalidateLimit = force ? Self.manualRevalidateBatch : Self.automaticRevalidateBatch
        let revalidateCandidates = itemsByCode.keys
            .filter { incoming[$0] == nil }
            .sorted { lhs, rhs in
                let l = checked[lhs] ?? 0
                let r = checked[rhs] ?? 0
                if l != r { return l < r }
                return lhs < rhs
            }
        let revalidateCodes = Array(revalidateCandidates.prefix(revalidateLimit))
        if !revalidateCodes.isEmpty {
            if Task.isCancelled { throw CancellationError() }
            let refreshed = await fetchDetailItems(codes: revalidateCodes, progressTitle: "正在校验已有资源")
            for item in refreshed {
                incoming[item.code] = LTXCatalogCodec.mergeItem(existing: incoming[item.code], incoming: item)
            }
            // 已尝试的条目（含失败）都推进游标，避免每次打开都卡在同一批慢/失效条目。
            for code in revalidateCodes { checked[code] = nowStamp }
        }

        // 下架对账安全阈值：sitemap 解析数量至少达到本地活性目录 50% 且不少于 500 条，才清理远端消失条目。
        var authoritativeCodes: Set<String>?
        if !sitemapCodes.isEmpty {
            let sitemapSet = Set(sitemapCodes)
            let unionSet = Set(sitemapCodes + homeCodes)
            let localCount = max(itemsByCode.count, 1)
            let minSafe = max(500, Int(Double(localCount) * 0.50))
            if sitemapSet.count >= minSafe {
                authoritativeCodes = unionSet
            } else {
                MOMRuntimeLog.log("[LTX] sitemap 条数低于安全阈值，跳过下架清理 sitemap=\(sitemapSet.count) local=\(localCount)")
            }
        }

        if Task.isCancelled { throw CancellationError() }
        let outcomeRaw = LTXCatalogCodec.reconcile(
            existing: itemsByCode,
            incoming: Array(incoming.values),
            authoritativeCodes: authoritativeCodes
        )
        let outcome = LTXSyncOutcome(
            added: outcomeRaw.added,
            updated: outcomeRaw.updated,
            removed: outcomeRaw.removed,
            failedNew: failedNew
        )

        var nextChecked = checked
        for code in outcomeRaw.removedCodes { nextChecked.removeValue(forKey: code) }
        nextChecked = nextChecked.filter { outcomeRaw.merged[$0.key] != nil }

        var metaChanged = false
        if let authoritativeCodes {
            let remoteCount = authoritativeCodes.count
            if meta.remoteTotal != remoteCount { meta.remoteTotal = remoteCount; metaChanged = true }
        } else if sitemapCodes.count > meta.remoteTotal {
            meta.remoteTotal = sitemapCodes.count
            metaChanged = true
        }
        // 公开通道无法确认整份目录新旧时清空 API 版本标记，下一次已过门检查会重新对账。
        if !meta.remoteSnapshot.isEmpty { meta.remoteSnapshot = ""; metaChanged = true }
        if meta.remoteUpdatedAt != 0 { meta.remoteUpdatedAt = 0; metaChanged = true }
        if meta.checkedAt != nextChecked { meta.checkedAt = nextChecked; metaChanged = true }

        if outcomeRaw.hasChanges {
            applyMerged(outcomeRaw.merged)
        }
        if outcomeRaw.hasChanges || metaChanged {
            saveCache()
        }
        return (outcome, outcomeRaw.hasChanges)
    }

    private func fetchOptionalText(url: URL?, timeout: TimeInterval, attempts: Int) async -> String {
        guard let url else { return "" }
        return (try? await fetchText(url: url, timeout: timeout, attempts: attempts)) ?? ""
    }

    /// 详情抓取：并发 24 路滑动执行，每完成一批更新进度；单条短超时与有限重试，避免个别慢请求拖住整次刷新。
    private func fetchDetailItems(codes: [String], progressTitle: String) async -> [LTXItem] {
        guard !codes.isEmpty else { return [] }
        var collected: [LTXItem] = []
        collected.reserveCapacity(codes.count)
        var index = 0
        var processed = 0
        while index < codes.count {
            if Task.isCancelled { break }
            let end = min(codes.count, index + Self.detailConcurrency)
            let chunk = Array(codes[index..<end])
            let chunkStart = index
            await withTaskGroup(of: LTXItem?.self) { group in
                for code in chunk {
                    group.addTask { [weak self] in
                        guard let self else { return nil }
                        return await self.fetchDetailItem(code: code)
                    }
                }
                var chunkDone = 0
                for await item in group {
                    chunkDone += 1
                    processed = chunkStart + chunkDone
                    if let item { collected.append(item) }
                    if processed % 8 == 0 || processed == codes.count {
                        syncSummary = "\(progressTitle) \(processed)/\(codes.count)…"
                    }
                }
            }
            index = end
        }
        if processed < codes.count {
            syncSummary = "\(progressTitle) \(processed)/\(codes.count)…"
        }
        return collected
    }

    private func fetchDetailItem(code: String) async -> LTXItem? {
        guard let encoded = code.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "\(baseURL)/movie/\(encoded)") else { return nil }
        do {
            let html = try await fetchText(url: url, timeout: 15, attempts: 4)
            return LTXCatalogCodec.parseMovieHTML(html, fallbackCode: code)
        } catch {
            if !(error is CancellationError) {
                MOMRuntimeLog.log("[LTX] 详情同步失败 code=\(code) error=\(error.localizedDescription)")
            }
            return nil
        }
    }

    private func networkSession() -> URLSession {
        if let session { return session }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 40
        config.httpMaximumConnectionsPerHost = Self.detailConcurrency
        config.httpShouldUsePipelining = true
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let created = LTXProxySupport.makeSession(configuration: config)
        session = created
        return created
    }

    private func waitForRateLimitIfNeeded() async {
        guard let until = rateLimitUntil else { return }
        let remaining = until.timeIntervalSinceNow
        if remaining > 0 {
            let capped = min(remaining, 70)
            try? await Task.sleep(nanoseconds: UInt64(max(0.05, capped) * 1_000_000_000))
        }
    }

    private func fetchText(url: URL, timeout: TimeInterval = 25, attempts: Int = 4) async throws -> String {
        let activeSession = networkSession()
        var lastError: Error = LTXError.network("未知错误")
        for attempt in 0..<attempts {
            if Task.isCancelled { throw LTXError.cancelled }
            // 24 路并发仍在途，但按全局 0.12s 错峰发起，避免瞬时齐发触发站点限流。
            var scheduled = false
            while !scheduled {
                if Task.isCancelled { throw LTXError.cancelled }
                await waitForRateLimitIfNeeded()
                if let until = rateLimitUntil, until > Date() { continue }
                let slot = max(Date(), nextRequestSlot)
                nextRequestSlot = slot.addingTimeInterval(Self.requestSpacing)
                let delay = slot.timeIntervalSinceNow
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
                if let until = rateLimitUntil, until > Date() { continue }
                scheduled = true
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = timeout
            request.setValue(LTXClient.defaultUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://ltxlib.dpdns.org/", forHTTPHeaderField: "Referer")
            request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            do {
                let (data, response) = try await activeSession.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw LTXError.invalidResponse("缺少 HTTP 响应")
                }
                if (200...299).contains(http.statusCode) {
                    return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                }
                lastError = LTXError.server(status: http.statusCode, message: "")
                if http.statusCode == 429 || http.statusCode == 503 {
                    let wait = Self.retryAfterSeconds(response: http, data: data)
                    rateLimitUntil = max(rateLimitUntil ?? .distantPast, Date().addingTimeInterval(wait))
                    MOMRuntimeLog.log("[LTX] 监控同步触发限流，冷却 \(Int(wait))s url=\(url.path)")
                    continue
                }
                if (500...599).contains(http.statusCode) {
                    let wait = UInt64((1.0 + Double(attempt)) * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: wait)
                    continue
                }
                throw lastError
            } catch let error as LTXError {
                lastError = error
                if case .server(let status, _) = error, status != 429, status != 503, !(500...599).contains(status) {
                    throw error
                }
            } catch is CancellationError {
                throw LTXError.cancelled
            } catch {
                lastError = error
                let wait = UInt64((0.8 + Double(attempt) * 0.9) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: wait)
            }
        }
        throw lastError
    }

    private static func retryAfterSeconds(response: HTTPURLResponse, data: Data) -> TimeInterval {
        if let header = response.value(forHTTPHeaderField: "Retry-After"), let seconds = Double(header), seconds > 0 {
            return min(max(seconds, 2), 90)
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        if let regex = try? NSRegularExpression(pattern: "\"retry_after\"\\s*:\\s*(\\d+(?:\\.\\d+)?)", options: []),
           let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length)),
           match.numberOfRanges > 1,
           let seconds = Double((text as NSString).substring(with: match.range(at: 1))), seconds > 0 {
            return min(max(seconds, 2), 90)
        }
        if text.contains("一分钟") { return 60 }
        return 30
    }
}

private struct LTXSyncOutcome {
    var added: Int = 0
    var updated: Int = 0
    var removed: Int = 0
    var failedNew: Int = 0
}

private struct LTXCatalogMeta {
    var remoteTotal: Int = 0
    var remoteSnapshot: String = ""
    var remoteUpdatedAt: Int64 = 0
    var apiFullSyncAt: TimeInterval = 0
    var checkedAt: [String: Int64] = [:]
}

private struct LTXCatalogFile: Codable {
    let schema: Int?
    let source: String?
    let generatedAt: String?
    let sourceUpdatedAt: Int64?
    let total: Int?
    let linksIncluded: Int?
    let items: [LTXItem]
    let remoteTotal: Int?
    let remoteSnapshot: String?
    let remoteUpdatedAt: Int64?
    let apiFullSyncAt: Double?
    let checkedAt: [String: Int64]?

    init(
        schema: Int?,
        source: String?,
        generatedAt: String?,
        sourceUpdatedAt: Int64?,
        total: Int?,
        linksIncluded: Int?,
        items: [LTXItem],
        remoteTotal: Int? = nil,
        remoteSnapshot: String? = nil,
        remoteUpdatedAt: Int64? = nil,
        apiFullSyncAt: Double? = nil,
        checkedAt: [String: Int64]? = nil
    ) {
        self.schema = schema
        self.source = source
        self.generatedAt = generatedAt
        self.sourceUpdatedAt = sourceUpdatedAt
        self.total = total
        self.linksIncluded = linksIncluded
        self.items = items
        self.remoteTotal = remoteTotal
        self.remoteSnapshot = remoteSnapshot
        self.remoteUpdatedAt = remoteUpdatedAt
        self.apiFullSyncAt = apiFullSyncAt
        self.checkedAt = checkedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try? c.decode(Int.self, forKey: .schema)
        source = try? c.decode(String.self, forKey: .source)
        generatedAt = try? c.decode(String.self, forKey: .generatedAt)
        if let v = try? c.decode(Int64.self, forKey: .sourceUpdatedAt) { sourceUpdatedAt = v }
        else if let n = try? c.decode(Double.self, forKey: .sourceUpdatedAt) { sourceUpdatedAt = Int64(n) }
        else { sourceUpdatedAt = 0 }
        total = try? c.decode(Int.self, forKey: .total)
        linksIncluded = try? c.decode(Int.self, forKey: .linksIncluded)
        items = (try? c.decode([LTXItem].self, forKey: .items)) ?? []
        remoteTotal = try? c.decode(Int.self, forKey: .remoteTotal)
        remoteSnapshot = try? c.decode(String.self, forKey: .remoteSnapshot)
        remoteUpdatedAt = try? c.decode(Int64.self, forKey: .remoteUpdatedAt)
        apiFullSyncAt = try? c.decode(Double.self, forKey: .apiFullSyncAt)
        checkedAt = try? c.decode([String: Int64].self, forKey: .checkedAt)
    }

    enum CodingKeys: String, CodingKey {
        case schema, source, generatedAt, sourceUpdatedAt, total, linksIncluded, items
        case remoteTotal, remoteSnapshot, remoteUpdatedAt, apiFullSyncAt, checkedAt
    }
}
