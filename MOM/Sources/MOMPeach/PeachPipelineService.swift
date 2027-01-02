import Foundation
import Combine
import MOMDesign
#if canImport(UIKit)
import UIKit
#endif

/// 115 扫描/入库/刮削/同步流水线（对齐 5.1 PeachPipelineService）：
/// 扫描（发现候选，暂不入库）→ 入库（写入媒体库；产物齐全的直接计入入库，并由「入库」高并发读取 115 NFO 到内存解析，
/// 封面/剧照登记 mom115:// 在线直读不落盘；其余进入待刮削）→ 在线刮削（只处理未刮削/失败条目）→ 产物落盘 → 同步队列。
/// 四个动作在任务中心用 iOS 原生右滑按钮分别触发，互不混用。
@MainActor
public final class PeachPipelineService: ObservableObject {
    public static let shared = PeachPipelineService()
    /// 在线刮削工作队列并发天花板：由内存画像按可用内存动态收敛（默认目标 12 路，压力模式 1 路）。
    private nonisolated static let scrapeWorkerCeiling = 12

    @Published public private(set) var progress = PeachPipelineProgress()
    @Published public private(set) var recoverableSession: PeachPipelineSessionStore.RecoverableSession?

    private var currentTask: Task<Void, Never>?
    private var generation = 0
    private var runStartedAt = Date()
    private var scanEtaAnchor: (directories: Int, elapsed: TimeInterval)?
    private var pendingBatchRecords: [PeachMediaRecord] = []
    private var pendingBatchFlushTask: Task<Void, Never>?
    private var pendingScanUpdate: PeachScanUpdate?
    private var scanProgressFlushTask: Task<Void, Never>?
    private var activeScanImportAfterScan = false
    private var lastSessionPersistAt = Date.distantPast
    // 当前正在执行的刮削队列与断点状态（MainActor 串行访问；切后台/取消时强制落盘）。
    private var activeScrapeQueue: PeachScrapeQueueState?
    private var activeScrapeMode = "queue"
    private var activeScrapeForceFresh = false
    private var activeScrapeRecordIDs: [String] = []
    private var activeScrapeCreatedAt = Date()
    private var lastScrapeCheckpointAt = Date.distantPast
    private var lastScrapeCheckpointApplied = -1

    /// 本次刮削如何对待已有断点：开始按钮（any）优先续接任意未完成任务；恢复卡（matching）按原模式续接；
    /// 用户主动点“重新刮削”（fresh）开新任务并覆盖旧断点；仅索引按需水化（disabled）不碰主任务断点。
    private enum ScrapeResumePolicy {
        case any
        case matching
        case fresh
        case disabled
    }

    private init() {
        recoverableSession = PeachPipelineSessionStore.shared.recoverableSession()
        PeachMemoryGovernor.shared.start()
#if canImport(UIKit)
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.persistStateForBackground()
            }
        }
#endif
    }

    private func persistStateForBackground() {
        PeachLibraryStore.shared.flushSaveAsync()
        persistScrapeCheckpoint(force: true)
        if progress.running, progress.operation.contains("扫描") {
            let total = max(progress.scanTotal, progress.scanDiscoveredDirectories, progress.scanDirectories)
            PeachPipelineSessionStore.shared.noteScanSessionActive(
                true,
                paused: false,
                source: PeachMediaSource.cloud115.rawValue,
                resumedIdentifiers: [],
                foundCount: progress.scanFound,
                importAfterScan: activeScanImportAfterScan,
                directoriesProcessed: progress.scanDirectories,
                directoriesTotal: total
            )
        }
        PeachLog("切后台：媒体库已落盘，刮削断点已强制保存（运行中=\(progress.running) 操作=\(progress.operation)）")
    }

    private func clearActiveScrapeState() {
        activeScrapeQueue = nil
        activeScrapeMode = "queue"
        activeScrapeForceFresh = false
        activeScrapeRecordIDs = []
        lastScrapeCheckpointAt = .distantPast
        lastScrapeCheckpointApplied = -1
    }

    /// 刮削断点落盘：运行中每 5 条或 1.5 秒写一次（进程被杀最多丢 1.5 秒结果），切后台/取消/完成强制写。
    private func persistScrapeCheckpoint(force: Bool = false) {
        guard let queue = activeScrapeQueue else { return }
        let now = Date()
        let appliedDelta = queue.completed - lastScrapeCheckpointApplied
        guard force || appliedDelta >= 5 || now.timeIntervalSince(lastScrapeCheckpointAt) >= 1.5 else { return }
        let checkpoint = queue.makeCheckpoint(
            mode: activeScrapeMode,
            forceFresh: activeScrapeForceFresh,
            createdAt: activeScrapeCreatedAt,
            updatedAt: now
        )
        PeachScrapeCheckpointStore.shared.save(checkpoint)
        lastScrapeCheckpointAt = now
        lastScrapeCheckpointApplied = queue.completed
        if force {
            PeachLog("刮削断点已保存：模式=\(activeScrapeMode) 已完成=\(checkpoint.completed)/\(checkpoint.total) 失败=\(checkpoint.failed) 剩余=\(checkpoint.pendingIDs.count)")
        }
    }

    public var isRunning: Bool { progress.running }

    private struct ProcessOutcome: Sendable {
        var record: PeachMediaRecord
        var metadata: PeachMediaMetadata
        var status: PeachMediaStatus
        var existing: Bool
        var bundle: PeachArtifactBundle?
        var errorMessage: String
        var cancelled: Bool = false
    }

    private nonisolated static func cancelledOutcome(record: PeachMediaRecord) -> ProcessOutcome {
        ProcessOutcome(record: record, metadata: PeachMediaMetadata(), status: .failed, existing: false, bundle: nil, errorMessage: "任务已取消", cancelled: true)
    }

    /// 入库读取 115 产物（NFO 内存解析；封面/剧照在线直读不落盘）的并发单元结果。
    private struct ImportHydrationOutcome: Sendable {
        var record: PeachMediaRecord
        var metadata: PeachMediaMetadata?
        var errorMessage: String
        var cancelled: Bool
        var fatalMessage: String?
    }

    private struct ImportHydrationSummary: Sendable {
        var attempted: Int
        var hydrated: Int
        var failed: Int
        var cancelled: Bool
        var fatalMessage: String?
    }

    /// 入库读取 115 产物并发数：NFO 很小、目录条目来自扫描快照不列目录，24 路并发下载 NFO；
    /// 每 40 条合并成 1 次批量 downurl（避免 0.7/s 的 downurl 限速门被逐条请求打满）；
    /// 封面/剧照不在入库阶段下载，后续按需由 Peach115OnlineArtifactLoader 24 路并发批量取链在线预览。
    private nonisolated static let importHydrationConcurrency = 24
    private nonisolated static let importHydrationBatchSize = Peach115DownurlBatchPlanner.importNFOBatchSize

    // MARK: - 公开入口（四个动作）

    /// 「扫描」：发现候选并暂存，同时把不符合入库条件的记录实时归入未刮削。
    public func startScan() {
        launch { [self] in
            await runPipeline(scanOnly: true, importAfterScan: false, scrape: false, forceFresh: false, explicitRecords: nil, scrapeMode: "queue", scrapeRecordIDs: [])
        }
    }

    /// 「入库」：把上次扫描暂存的候选收敛进媒体库；产物齐全的直接计入入库。
    /// 扫描结果没有候选且没有待读 115 产物时，入库按钮禁用，入口本身也拒绝空转。
    public func startImport() {
        let hasInbox = PeachScanInboxStore.shared.count > 0
        let hasHydration = !PeachLibraryStore.shared.hydrationItems.isEmpty
        guard hasInbox || hasHydration else {
            setProgress(state: "pendingAction", operation: "入库", message: "扫描结果中没有符合入库条件的条目，入库按钮已禁用", total: 0)
            PeachLog("入库跳过：扫描暂存 0 条且没有待读 115 产物，入库按钮不可用")
            return
        }
        launch { [self] in
            await runImport()
        }
    }

    /// 「扫描与入库」：扫描后立即入库（首页/设置页的合并入口）。
    public func startScanOnly() {
        launch { [self] in
            await runPipeline(scanOnly: true, importAfterScan: true, scrape: false, forceFresh: false, explicitRecords: nil, scrapeMode: "queue", scrapeRecordIDs: [])
        }
    }

    /// 「立即全量对账」：忽略目录快照与旧增量断点，重新列全部 115 目录并入库；
    /// 完成后刷新 scan-catalog-115.json 的 lastFullScanAt，作为下一次全量对账的计时起点。
    public func startFullScanReconciliation() {
        launch { [self] in
            await runPipeline(scanOnly: true, importAfterScan: true, scrape: false, forceFresh: false, explicitRecords: nil, scrapeMode: "queue", scrapeRecordIDs: [], forceFullScan: true)
        }
    }

    /// 「刮削」：只对未刮削/失败条目执行在线番号链刮削；符合入库条件的条目由「入库」并发读取 115 产物，不再进刮削队列。
    public func startScrapeOnly() {
        launch { [self] in
            await runPipeline(scanOnly: false, importAfterScan: false, scrape: true, forceFresh: false, explicitRecords: nil, scrapeMode: "queue", scrapeRecordIDs: [], scrapeResumePolicy: .any)
        }
    }

    /// 仅索引 STRM 条目详情页按需水化：只处理这一条，按 original_dir 回 115 原目录读 NFO/封面/剧照。
    public func hydrateIndexItemIfNeeded(recordID: String) {
        guard !progress.running,
              let item = PeachLibraryStore.shared.item(for: recordID),
              item.record.isSTRMIndexOnly,
              item.needsMetadataHydration else { return }
        launch { [self] in
            await runPipeline(scanOnly: false, importAfterScan: false, scrape: true, forceFresh: false, explicitRecords: [item.record], scrapeMode: "explicit", scrapeRecordIDs: [recordID], scrapeResumePolicy: .disabled)
        }
    }

    /// 「全流程」：扫描 + 入库 + 刮削。
    public func startFullPipeline() {
        launch { [self] in
            await runPipeline(scanOnly: true, importAfterScan: true, scrape: true, forceFresh: false, explicitRecords: nil, scrapeMode: "queue", scrapeRecordIDs: [], scrapeResumePolicy: .any)
        }
    }

    /// 「同步」：手动续传/重试 115 上传队列（刮削阶段已自动入队，这里用于停止后继续或失败重试）。
    public func startSync() {
        guard !progress.running else { return }
        let uploads = Peach115UploadCoordinator.shared
        guard !Peach115AccountStore.shared.accounts.isEmpty else {
            progress.state = "failed"
            progress.operation = "同步"
            progress.message = "尚未登录 115 网盘，无法同步产物"
            return
        }
        let waiting = uploads.pendingCount
        let failed = uploads.failedCount
        uploads.resumeAll()
        progress.state = "success"
        progress.operation = "同步"
        progress.total = waiting + failed
        progress.completed = 0
        progress.message = waiting + failed > 0
            ? "已启动 115 同步：续传 \(waiting) 条 · 重试失败 \(failed) 条"
            : "115 同步队列为空，刮削完成 1 条会自动入队"
        progress.elapsed = 0
        PeachLog("手动同步：pending=\(waiting) failed=\(failed)")
    }

    public func rescrapeAll() {
        let records = PeachLibraryStore.shared.scrapedItems.map(\.record)
        launch { [self] in
            await runPipeline(scanOnly: false, importAfterScan: false, scrape: true, forceFresh: true, explicitRecords: records, scrapeMode: "rescrapeAll", scrapeRecordIDs: [], scrapeResumePolicy: .fresh)
        }
    }

    public func retry(record: PeachMediaRecord) {
        launch { [self] in
            await runPipeline(scanOnly: false, importAfterScan: false, scrape: true, forceFresh: true, explicitRecords: [record], scrapeMode: "explicit", scrapeRecordIDs: [record.id], scrapeResumePolicy: .fresh)
        }
    }

    /// 5.1 未刮削页「一键重新刮削」：针对全部未刮削/失败条目，forceFresh 不复用旧缓存与旧失败数据。
    public func rescrapeUnscraped() {
        let records = PeachLibraryStore.shared.unscrapedItems.map(\.record)
        launch { [self] in
            await runPipeline(scanOnly: false, importAfterScan: false, scrape: true, forceFresh: true, explicitRecords: records, scrapeMode: "unscraped", scrapeRecordIDs: [], scrapeResumePolicy: .fresh)
        }
    }

    /// 5.1 手动搜索：管线任务运行中拒绝；后台调用真实刮削源每批 3 并发聚合，不占管线 worker。
    public func searchMetadata(query: String, record: PeachMediaRecord) async throws -> [PeachMediaMetadata] {
        if progress.running {
            throw PeachScrapeFailure.transient("已有扫描或刮削任务进行中，请停止后再手动搜索")
        }
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { throw PeachScrapeFailure.miss("请输入要搜索的番号或名称") }
        // 不再 Task.detached：脱离视图取消后仍会在后台跑完整批慢源，返回页面时与主线程/过门会话争抢导致卡死。
        // 直接把当前 Task 的取消传给 scraper，离开搜索页会立刻取消未完成源。
        return try await PeachMetadataScraper.shared.search(query: keyword, record: record)
    }

    /// 5.1 手动搜索结果确认：保存封面、写入 NFO 并更新媒体库条目；返回写入后的条目与产物包。
    public func rescrape(record: PeachMediaRecord, using metadata: PeachMediaMetadata) async throws -> PeachLibraryItem {
        if progress.running {
            throw PeachScrapeFailure.transient("已有扫描或刮削任务进行中，请停止后再手动搜索")
        }
        var next = metadata
        let code = PeachScrapeArtifacts.shared.codeForMetadata(next, record: record) ?? next.normalizedNumber
        if next.normalizedNumber.isEmpty { next.normalizedNumber = code }
        if !next.actorNames.isEmpty {
            let avatars = PeachActressService.shared.resolveActorAvatars(names: next.actorNames)
            try Task.checkCancellation()
            for (name, url) in avatars where !url.isEmpty {
                if next.actorAvatarURLStrings[name] == nil { next.actorAvatarURLStrings[name] = url }
            }
        }
        let config = PeachSettingsStore.shared.snapshot()
        let bundle = try await PeachScrapeArtifacts.shared.writeArtifacts(metadata: next, record: record, config: config.artifactConfig)
        try Task.checkCancellation()
        let missing = PeachScrapeArtifacts.shared.missingRequiredArtifactLabels(bundle: bundle, config: config.artifactConfig)
        guard missing.isEmpty else {
            throw PeachError.message("刮削产物不完整（缺 \(missing.joined(separator: "/"))），未标记为已刮削")
        }
        let posterPath = bundle.files.first(where: { $0.kind == .poster })?.path ?? ""
        let nfoPath = bundle.files.first(where: { $0.kind == .nfo })?.path ?? ""
        PeachLibraryStore.shared.upsert(
            record: record,
            metadata: next,
            status: .scraped,
            lastError: "",
            localPosterPath: posterPath,
            localNfoPath: nfoPath
        )
        PeachLibraryStore.shared.markHydrated(recordID: record.id)
        PeachLibraryStore.shared.flushSaveAsync()
        if config.autoUploadArtifacts, record.source == .cloud115, !bundle.files.isEmpty {
            _ = Peach115UploadCoordinator.shared.enqueue(record: record, code: bundle.code, artifactFiles: bundle.files)
        }
        let item = PeachLibraryStore.shared.item(for: record.id)
            ?? PeachLibraryItem(record: record, metadata: next, status: .scraped, localPosterPath: posterPath, localNfoPath: nfoPath)
        PeachLog("手动重新刮削完成 record=\(record.id) code=\(code) source=\(next.sourceName)")
        return item
    }

    public func adoptRecoverableSession() {
        guard let session = PeachPipelineSessionStore.shared.adoptRecoverableSession() else {
            recoverableSession = nil
            return
        }
        recoverableSession = nil
        if session.scanActive {
            launch { [self] in
                await runPipeline(scanOnly: true, importAfterScan: session.scanImportAfterScan, scrape: false, forceFresh: false, explicitRecords: nil, scrapeMode: "queue", scrapeRecordIDs: [])
            }
        } else if session.scrapeActive {
            let mode = session.scrapeMode
            // 有匹配断点时不需要重建整条队列（尤其 rescrapeAll 不再把已完成的条目重新塞回来）；
            // 只有断点丢失时才从会话模式回退重建待处理列表。
            let hasCheckpoint = PeachScrapeCheckpointStore.shared.loadMatching(mode: mode, forceFresh: session.scrapeForceFresh) != nil
            let explicit: [PeachMediaRecord]?
            if hasCheckpoint {
                explicit = nil
            } else {
                switch mode {
                case "explicit":
                    explicit = session.scrapeRecordIDs.compactMap { PeachLibraryStore.shared.item(for: $0)?.record }
                case "rescrapeAll":
                    explicit = PeachLibraryStore.shared.scrapedItems.map(\.record)
                case "unscraped":
                    explicit = PeachLibraryStore.shared.unscrapedItems.map(\.record)
                default:
                    explicit = nil
                }
            }
            PeachLog("恢复上次刮削会话：模式=\(mode) 断点=\(hasCheckpoint ? "命中" : "缺失，按会话重建") 已完成=\(session.scrapeCompleted)/\(session.scrapeTotal)")
            launch { [self] in
                await runPipeline(scanOnly: false, importAfterScan: false, scrape: true, forceFresh: session.scrapeForceFresh, explicitRecords: explicit, scrapeMode: mode, scrapeRecordIDs: session.scrapeRecordIDs, scrapeResumePolicy: .matching)
            }
        }
    }

    public func discardRecoverableSession() {
        let session = recoverableSession ?? PeachPipelineSessionStore.shared.recoverableSession()
        PeachPipelineSessionStore.shared.discardRecoverableSession()
        PeachScrapeCheckpointStore.shared.clear()
        try? FileManager.default.removeItem(at: PeachPaths.databaseFile("scan-checkpoint-115.json"))
        if session?.scanActive == true {
            let pruned = PeachLibraryStore.shared.pruneCloudUnscraped(keepingIDs: [])
            PeachLibraryStore.shared.flushSaveAsync()
            PeachLog("丢弃扫描会话：已清除扫描/刮削断点，清理旧云盘未刮削 \(pruned) 条")
        } else {
            PeachLog("丢弃未完成会话：已清除扫描/刮削断点")
        }
        recoverableSession = nil
    }

    public func cancel() {
        guard progress.running else { return }
        // 先落断点再发取消信号：即使后台 worker 还有慢源没收尾，也不会丢已完成进度。
        progress.state = "cancelling"
        progress.message = "正在停止任务并保存断点…"
        progress.elapsed = elapsed
        PeachLog("收到停止请求：操作=\(progress.operation) 阶段=保存断点")
        persistScrapeCheckpoint(force: true)
        PeachLibraryStore.shared.flushSaveAsync()
        // 取消父任务：刮削工作池的 AsyncStream 由 onCancel 立即 finish，界面马上退出“停止中”；
        // 注意绝不在取消回调里跨栈帧操作 TaskGroup（Swift 运行时会 SIGSEGV，点停止闪退的根因）。
        currentTask?.cancel()
        let uploads = Peach115UploadCoordinator.shared
        if uploads.pendingCount > 0 || uploads.uploadingCount > 0 || progress.operation.contains("刮削") || progress.operation.contains("同步") {
            uploads.stopAll()
        }
    }

    private func launch(_ work: @escaping @MainActor () async -> Void) {
        guard !progress.running else { return }
        runStartedAt = Date()
        progress = PeachPipelineProgress()
        progress.running = true
        progress.elapsed = 0
        let ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { break }
                guard !Task.isCancelled, let self, self.progress.running else { break }
                let nextElapsed = max(0, Date().timeIntervalSince(self.runStartedAt))
                // 计时器每 250ms 唤醒一次保持内部精度，但只在整秒变化时才写 @Published：
                // 避免每秒 4 次无意义地让整个任务中心 SwiftUI 树重算。
                if Int(nextElapsed) != Int(self.progress.elapsed) {
                    self.progress.elapsed = nextElapsed
                }
            }
        }
        let task = Task { @MainActor in
            await work()
            self.progress.running = false
            self.progress.elapsed = max(0, Date().timeIntervalSince(self.runStartedAt))
            self.currentTask = nil
            PeachLibraryStore.shared.flushSaveAsync()
            ticker.cancel()
        }
        currentTask = task
    }

    private var elapsed: TimeInterval { max(0, Date().timeIntervalSince(runStartedAt)) }

    /// 扫描批次实时收敛到媒体库：产物齐全的直接入已入库/待水化，不齐全的实时归入未刮削；
    /// 同一记录后续被父目录重判为齐全时，upsertScanResults 会安全升级，不会把已入库降级。
    private func ingestScanRecordsLive(_ batch: [PeachMediaRecord]) {
        guard !batch.isEmpty else { return }
        _ = PeachLibraryStore.shared.upsertScanResults(records: batch, immediateSave: false)
        PeachLibraryStore.shared.scheduleSave()
    }

    private func enqueueScanBatch(_ batch: [PeachMediaRecord], runGeneration: Int) {
        guard !batch.isEmpty else { return }
        pendingBatchRecords.append(contentsOf: batch)
        guard pendingBatchFlushTask == nil else { return }
        pendingBatchFlushTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 400_000_000) } catch { return }
            guard let self else { return }
            self.pendingBatchFlushTask = nil
            let merged = self.pendingBatchRecords
            self.pendingBatchRecords.removeAll(keepingCapacity: true)
            guard !merged.isEmpty, self.generation == runGeneration else { return }
            self.ingestScanRecordsLive(merged)
        }
    }

    private func flushScanBatch(runGeneration: Int) {
        pendingBatchFlushTask?.cancel()
        pendingBatchFlushTask = nil
        let merged = pendingBatchRecords
        pendingBatchRecords.removeAll(keepingCapacity: true)
        guard !merged.isEmpty, self.generation == runGeneration else { return }
        ingestScanRecordsLive(merged)
        PeachLibraryStore.shared.flushSaveAsync()
    }

    private func setProgress(state: String, operation: String? = nil, message: String, total: Int? = nil) {
        var next = progress
        next.state = state
        if let operation { next.operation = operation }
        next.message = message
        if let total { next.total = total }
        next.elapsed = elapsed
        if next != progress { progress = next }
    }

    /// 扫描进度先合并再单次发布：扫描器心跳/分页/目录切换可能同一时刻连发多条，
    /// 若每条都直接改 @Published 的多个字段，会把任务中心和常驻媒体库页面反复重排。
    private func enqueueScanProgress(_ update: PeachScanUpdate, runGeneration: Int) {
        pendingScanUpdate = update
        guard scanProgressFlushTask == nil else { return }
        scanProgressFlushTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            guard let self else { return }
            self.scanProgressFlushTask = nil
            guard self.generation == runGeneration, let pending = self.pendingScanUpdate else { return }
            self.pendingScanUpdate = nil
            self.applyScanProgress(pending)
        }
    }

    private func applyScanProgress(_ update: PeachScanUpdate) {
        var next = progress
        next.scanFound = update.found
        next.scanDirectories = update.directoriesProcessed
        next.scanQueuedDirectories = update.directoriesQueued
        next.scanDiscoveredDirectories = max(update.directoriesDiscovered, next.scanDiscoveredDirectories)
        next.scanTotal = max(next.scanTotal, update.directoriesDiscovered, update.directoriesProcessed, update.directoriesQueued)
        next.scanPages = update.pages
        next.scanCurrent = update.current
        if update.junkScanCompleted {
            next.scanJunkCandidates = update.junkCandidateCount
            next.scanJunkCompleted = true
        }
        next.elapsed = self.elapsed
        if update.pages > 0 || update.directoriesQueued > 0 || update.directoriesProcessed > 0 || update.directoriesDiscovered > 0 {
            let totalDirs = max(next.scanTotal, 1)
            var etaText = ""
            if update.directoriesProcessed >= 1 {
                if self.scanEtaAnchor == nil {
                    self.scanEtaAnchor = (update.directoriesProcessed, next.elapsed)
                }
                let anchor = self.scanEtaAnchor ?? (update.directoriesProcessed, next.elapsed)
                let dirsDelta = update.directoriesProcessed - anchor.directories
                let timeDelta = next.elapsed - anchor.elapsed
                if dirsDelta >= 1, timeDelta > 0, totalDirs > update.directoriesProcessed {
                    let secondsPerDir = timeDelta / Double(dirsDelta)
                    let remaining = Double(totalDirs - update.directoriesProcessed) * secondsPerDir
                    if remaining.isFinite, remaining > 0 {
                        etaText = remaining >= 60 ? " · 预计剩余约 \(Int((remaining / 60).rounded(.up))) 分钟" : " · 预计剩余约 \(Int(remaining.rounded(.up))) 秒"
                    }
                }
            }
            next.message = "正在扫描 115：已扫描 \(update.directoriesProcessed)/\(totalDirs) · 第 \(update.pages) 页 · 视频 \(update.found) 条\(etaText) · \(update.current)"
            if Date().timeIntervalSince(lastSessionPersistAt) >= 3 {
                lastSessionPersistAt = Date()
                PeachPipelineSessionStore.shared.noteScanSessionActive(
                    true,
                    paused: false,
                    source: PeachMediaSource.cloud115.rawValue,
                    resumedIdentifiers: [],
                    foundCount: update.found,
                    importAfterScan: activeScanImportAfterScan,
                    directoriesProcessed: update.directoriesProcessed,
                    directoriesTotal: totalDirs
                )
            }
        } else {
            next.message = "正在扫描：已扫描 \(update.directoriesProcessed)/\(max(next.scanTotal, 1)) · 视频 \(update.found) 条 · \(update.current)"
        }
        if next != progress { progress = next }
    }

    /// 扫描器在真正列目录前回调：只合并/保留媒体库记录，绝不清理上一轮未刮削结果。
    /// 扫描结果跨轮次持久化：全新扫描、断点续扫、增量快照、72h 全量对账都保留上一轮未刮削/已入库，本轮记录按 id 合并更新。
    private func handleCloudScanPrepared(_ prepared: PeachCloudScanPrepared) {
        let store = PeachLibraryStore.shared
        switch prepared {
        case .fresh:
            store.flushSaveAsync()
            PeachLog("扫描对账：全新全量扫描保留上一轮记录 \(store.items.count) 条（未刮削 \(store.unscrapedItems.count) · 待读产物 \(store.hydrationItems.count) · 已入库 \(store.importedItems.count)），本轮结果合并写入")
        case .resumed(let records):
            _ = store.reconcileCloudScan(records: records)
            PeachLog("扫描对账：断点续扫记录 \(records.count) 条，保留旧未刮削并合并，媒体库未刮削 \(store.unscrapedItems.count) 条 · 已入库 \(store.importedItems.count) 条 · 待读 \(store.hydrationItems.count) 条")
        case .incremental(let records):
            _ = store.reconcileCloudScan(records: records)
            PeachLog("扫描对账：增量快照记录 \(records.count) 条，保留旧未刮削并合并，媒体库未刮削 \(store.unscrapedItems.count) 条 · 待读产物 \(store.hydrationItems.count) 条")
        }
    }

    // MARK: - 入库

    private func runImport() async {
        MOMBackgroundWorkGovernor.shared.beginHeavyWork("入库")
        defer { MOMBackgroundWorkGovernor.shared.endHeavyWork("入库") }
        progress.operation = "入库"
        progress.state = "importing"
        progress.message = "正在准备入库…"
        progress.elapsed = elapsed
        let store = PeachLibraryStore.shared
        let inbox = PeachScanInboxStore.shared.payload
        var writtenTotal = 0
        var writtenReady = 0
        var writtenPending = 0
        var hadInbox = false
        if let inbox, !inbox.records.isEmpty {
            hadInbox = true
            writtenTotal = inbox.records.count
            progress.total = inbox.records.count
            progress.completed = 0
            progress.failed = 0
            progress.scanFound = inbox.records.count
            progress.scanArtifactsReady = inbox.records.filter(\.scanArtifactsComplete).count
            progress.message = "正在写入媒体库：\(inbox.records.count) 条候选（产物齐全 \(progress.scanArtifactsReady) 条）…"
            progress.elapsed = elapsed
            let result = store.upsertScanResults(records: inbox.records, immediateSave: false)
            store.flushSaveAsync()
            PeachScanInboxStore.shared.clear()
            writtenReady = result.ready
            writtenPending = result.pending
            progress.importedCount = result.ready
            progress.importedReadyCount = result.ready
            progress.importedPendingCount = result.pending
            progress.completed = result.imported + result.pending
            progress.total = result.imported + result.pending
            progress.elapsed = elapsed
            PeachLog("入库写入媒体库：共 \(result.imported + result.pending) 条（\(result.ready) 条产物齐全直接入库 · \(result.pending) 条待刮削）")
        }
        let config = PeachSettingsStore.shared.snapshot()
        let summary = await hydrateImportedReadyItemsIfNeeded(config: config)
        let remaining = max(0, summary.attempted - summary.hydrated - summary.failed)
        if let fatal = summary.fatalMessage {
            var next = progress
            next.state = "pendingAction"
            next.operation = "入库读取"
            next.message = "入库读取已暂停：\(fatal)；已读取 115 产物 \(summary.hydrated)/\(summary.attempted) 条 · 失败 \(summary.failed) 条 · 剩余 \(remaining) 条保留待读，稍后点「入库」重试"
            next.elapsed = elapsed
            progress = next
            PeachLog("入库读取 115 产物暂停（致命错误）：\(fatal) 已读取=\(summary.hydrated)/\(summary.attempted) 失败=\(summary.failed) 剩余=\(remaining)")
            return
        }
        if summary.cancelled {
            var next = progress
            next.state = "cancelled"
            next.operation = "入库读取"
            next.message = "入库已暂停：已读取 115 产物 \(summary.hydrated)/\(summary.attempted) 条 · 失败 \(summary.failed) 条 · 剩余 \(remaining) 条保留待读，点「继续」或「入库」重试"
            next.elapsed = elapsed
            progress = next
            PeachLog("入库读取 115 产物暂停：已读取=\(summary.hydrated)/\(summary.attempted) 失败=\(summary.failed) 剩余=\(remaining) 库内待读=\(store.hydrationItems.count)")
            return
        }
        if !hadInbox && summary.attempted == 0 {
            setProgress(state: "pendingAction", operation: "入库", message: "没有待入库的扫描结果或待读 115 产物，请先点「扫描」", total: 0)
            return
        }
        var next = progress
        next.state = summary.failed == 0 ? "success" : "pendingAction"
        next.operation = "入库"
        next.importedCount = store.importedItems.count
        next.importedPendingCount = store.unscrapedItems.count
        next.importedReadyCount = hadInbox ? writtenReady : summary.hydrated
        if summary.attempted == 0 {
            next.total = 0
            next.completed = 0
            next.failed = 0
            next.message = "入库完成：写入媒体库 \(writtenTotal) 条（\(writtenReady) 条已有产物直接入库 · \(writtenPending) 条待刮削）"
        } else if hadInbox {
            next.message = "入库完成：写入媒体库 \(writtenTotal) 条（\(writtenReady) 条已有产物直接入库 · \(writtenPending) 条待刮削）；115 产物读取 \(summary.hydrated)/\(summary.attempted) 条（失败 \(summary.failed) 条，封面/剧照在线直读不落盘）"
        } else {
            next.message = "115 产物读取完成：\(summary.hydrated)/\(summary.attempted) 条（失败 \(summary.failed) 条，封面/剧照在线直读不落盘）"
        }
        next.elapsed = elapsed
        progress = next
        PeachLog("入库完成 imported=\(store.importedItems.count) 未刮削=\(store.unscrapedItems.count) 待读=\(store.hydrationItems.count) 115产物读取=\(summary.hydrated)/\(summary.attempted) 失败=\(summary.failed)")
    }

    /// 入库读取 115 产物：只处理「产物齐全已计入入库且待读」的条目，
    /// 每 40 条合并 1 次批量 downurl，24 路并发从 115 下载 NFO 到内存解析元数据（标题/演员等写入本地媒体库 JSON），
    /// 封面/剧照登记 mom115:// 在线地址不落盘。
    /// 不进入在线刮削队列、不计入待刮削；支持停止后保留待读，再次点「入库」只重试剩余的待读条目。
    private func hydrateImportedReadyItemsIfNeeded(config: PeachPipelineConfig) async -> ImportHydrationSummary {
        let store = PeachLibraryStore.shared
        let hydrationItems = store.hydrationItems
        guard !hydrationItems.isEmpty else {
            return ImportHydrationSummary(attempted: 0, hydrated: 0, failed: 0, cancelled: false, fatalMessage: nil)
        }
        let pending = hydrationItems.map(\.record)
        let artifactConfig = config.artifactConfig
        var next = progress
        next.operation = "入库读取"
        next.state = "reading115"
        next.total = pending.count
        next.completed = 0
        next.failed = 0
        next.existing = 0
        next.message = "正在从 115 读取 \(pending.count) 条已入库条目的 NFO/产物索引（\(Self.importHydrationConcurrency) 路 NFO 并发 · 每批 \(Self.importHydrationBatchSize) 条合并 1 次取链；封面/剧照在线直读，不下载到本地）…"
        next.elapsed = elapsed
        progress = next
        PeachLog("入库读取 115 产物开始：待读 \(pending.count) 条 · 并发 \(Self.importHydrationConcurrency) 路 NFO · 每批 \(Self.importHydrationBatchSize) 条合并 1 次 downurl（只下载 NFO 内存解析，封面/剧照在线预览不落盘）")
        let snapshotEntries = await Task.detached(priority: .utility) {
            PeachMediaScanner.loadCachedDirectoryEntries()
        }.value
        if !snapshotEntries.isEmpty {
            let seeded = Peach115MetadataReader.shared.seedDirectorySnapshots(snapshotEntries)
            PeachLog("入库读取 115 产物快照：载入 \(seeded) 个目录条目缓存（含产物 pickcode），待读条目不逐条复列 115")
        }
        if Task.isCancelled {
            return ImportHydrationSummary(attempted: pending.count, hydrated: 0, failed: 0, cancelled: true, fatalMessage: nil)
        }
        var cancelledDuringLoop = false
        var fatalMessage: String?
        var nextIndex = 0
        while nextIndex < pending.count {
            if Task.isCancelled {
                cancelledDuringLoop = true
                break
            }
            let end = min(nextIndex + Self.importHydrationBatchSize, pending.count)
            let chunk = Array(pending[nextIndex..<end])
            nextIndex = end
            PeachLog("入库读取 115 产物批次开始：本批 \(chunk.count) 条（每 \(Self.importHydrationBatchSize) 条合并 1 次 downurl）")
            let outcomes = await Self.hydrateImportedBatch(records: chunk, artifactConfig: artifactConfig)
            var stopLoop = false
            for outcome in outcomes {
                if outcome.cancelled {
                    cancelledDuringLoop = true
                    stopLoop = true
                    break
                }
                progress.completed += 1
                if let metadata = outcome.metadata {
                    store.applyHydrated(record: outcome.record, metadata: metadata)
                    let code = metadata.normalizedNumber.isEmpty ? outcome.record.name : metadata.normalizedNumber
                    progress.message = "已读取 115 产物 \(code)（\(progress.completed)/\(progress.total)）· 封面/剧照在线直读"
                    PeachLog("入库读取 115 产物成功 code=\(code)（\(progress.completed)/\(progress.total)）")
                } else {
                    store.recordImportHydrationFailure(recordID: outcome.record.id, message: outcome.errorMessage)
                    progress.failed += 1
                    progress.message = "\(outcome.record.name) 读取 115 产物失败：\(outcome.errorMessage)（\(progress.completed)/\(progress.total)）"
                    PeachLog("入库读取 115 产物失败 code=\(outcome.record.name) error=\(outcome.errorMessage)")
                }
                progress.elapsed = elapsed
                if let fatal = outcome.fatalMessage {
                    fatalMessage = fatal
                    stopLoop = true
                    break
                }
                if Task.isCancelled {
                    cancelledDuringLoop = true
                    stopLoop = true
                    break
                }
            }
            if stopLoop { break }
        }
        store.flushSaveAsync()
        let hydrated = max(0, progress.completed - progress.failed)
        let failed = progress.failed
        let cancelled = (Task.isCancelled || cancelledDuringLoop) && fatalMessage == nil
        PeachLog("入库读取 115 产物结束：已处理 \(progress.completed)/\(progress.total) 成功 \(hydrated) 失败 \(failed) 取消=\(cancelled) 剩余待读=\(store.hydrationItems.count)")
        return ImportHydrationSummary(attempted: pending.count, hydrated: hydrated, failed: failed, cancelled: cancelled, fatalMessage: fatalMessage)
    }

    /// 单批入库读取：本地条目直接读本地产物；115 条目交给 reader 批量取链（每批 1 次 downurl + 24 路并发下载 NFO）。
    /// 取消/认证/限流/冷却映射为 cancelled 或 fatalMessage，普通失败保留待读。
    private nonisolated static func hydrateImportedBatch(records: [PeachMediaRecord], artifactConfig: PeachArtifactConfig) async -> [ImportHydrationOutcome] {
        guard !records.isEmpty else { return [] }
        let reader = Peach115MetadataReader.shared
        var outcomes: [ImportHydrationOutcome] = []
        outcomes.reserveCapacity(records.count)
        var cloudRecords: [PeachMediaRecord] = []
        for record in records {
            if Task.isCancelled {
                outcomes.append(ImportHydrationOutcome(record: record, metadata: nil, errorMessage: "任务已取消", cancelled: true, fatalMessage: nil))
                return outcomes
            }
            if record.source == .local {
                if let local = reader.metadataFromLocalArtifacts(for: record, config: artifactConfig) {
                    outcomes.append(ImportHydrationOutcome(record: record, metadata: local, errorMessage: "", cancelled: false, fatalMessage: nil))
                } else {
                    outcomes.append(ImportHydrationOutcome(record: record, metadata: nil, errorMessage: "本地产物不完整或 NFO 无法解析", cancelled: false, fatalMessage: nil))
                }
            } else if record.source == .cloud115 {
                cloudRecords.append(record)
            } else {
                outcomes.append(ImportHydrationOutcome(record: record, metadata: nil, errorMessage: "当前条目不是 115 云端目录", cancelled: false, fatalMessage: nil))
            }
        }
        guard !cloudRecords.isEmpty else { return outcomes }
        do {
            let cloudOutcomes = try await reader.hydrateOnlineRecords(cloudRecords, config: artifactConfig)
            for outcome in cloudOutcomes {
                outcomes.append(ImportHydrationOutcome(
                    record: outcome.record,
                    metadata: outcome.metadata,
                    errorMessage: outcome.errorMessage,
                    cancelled: false,
                    fatalMessage: nil
                ))
            }
        } catch is CancellationError {
            outcomes.append(ImportHydrationOutcome(record: cloudRecords[0], metadata: nil, errorMessage: "任务已取消", cancelled: true, fatalMessage: nil))
        } catch let peach as PeachError {
            if peach.isCancellation || Task.isCancelled {
                outcomes.append(ImportHydrationOutcome(record: cloudRecords[0], metadata: nil, errorMessage: "任务已取消", cancelled: true, fatalMessage: nil))
                return outcomes
            }
            let message = peach.localizedDescription
            let fatal: String? = (peach.isAuth || message.contains("登录") || message.contains("冷却") || message.contains("风控") || message.contains("频率限制")) ? message : nil
            outcomes.append(ImportHydrationOutcome(record: cloudRecords[0], metadata: nil, errorMessage: message, cancelled: false, fatalMessage: fatal))
        } catch {
            if Task.isCancelled {
                outcomes.append(ImportHydrationOutcome(record: cloudRecords[0], metadata: nil, errorMessage: "任务已取消", cancelled: true, fatalMessage: nil))
                return outcomes
            }
            outcomes.append(ImportHydrationOutcome(record: cloudRecords[0], metadata: nil, errorMessage: error.localizedDescription, cancelled: false, fatalMessage: nil))
        }
        return outcomes
    }

    // MARK: - 主流程

    private func runPipeline(
        scanOnly: Bool,
        importAfterScan: Bool,
        scrape: Bool,
        forceFresh: Bool,
        explicitRecords: [PeachMediaRecord]?,
        scrapeMode: String = "queue",
        scrapeRecordIDs: [String] = [],
        scrapeResumePolicy: ScrapeResumePolicy = .fresh,
        forceFullScan: Bool = false
    ) async {
        MOMBackgroundWorkGovernor.shared.beginHeavyWork(scanOnly ? "115 扫描" : "刮削任务")
        defer { MOMBackgroundWorkGovernor.shared.endHeavyWork(scanOnly ? "115 扫描" : "刮削任务") }
        generation += 1
        let runGeneration = generation
        scanProgressFlushTask?.cancel()
        scanProgressFlushTask = nil
        pendingScanUpdate = nil
        pendingBatchFlushTask?.cancel()
        pendingBatchFlushTask = nil
        pendingBatchRecords.removeAll(keepingCapacity: true)
        progress = PeachPipelineProgress()
        runStartedAt = Date()
        scanEtaAnchor = nil
        lastSessionPersistAt = .distantPast
        activeScanImportAfterScan = importAfterScan
        progress.running = true
        progress.elapsed = 0
        let config = PeachSettingsStore.shared.snapshot()
        PeachMemoryGovernor.shared.start()
        // 5.1 内存画像：configured<=1 串行，否则上限 12 路，由 PeachMemoryGovernor 按真实可用内存动态推荐。
        PeachMemoryGovernor.shared.setScrapeCeiling(config.maxConcurrent <= 1 ? 1 : min(Self.scrapeWorkerCeiling, config.maxConcurrent))
        if forceFresh {
            PeachScraperCooldownCenter.shared.resetAll()
            PeachScrapeCacheStore.shared.clear()
            Peach115MetadataReader.shared.clearCache()
        }

        var records: [PeachMediaRecord] = []
        if scanOnly {
            progress.operation = importAfterScan ? "扫描与入库" : "扫描"
            progress.message = importAfterScan ? "正在扫描本地媒体与已挂载的 115 目录（完成后写入媒体库并读取 115 产物）…" : "正在扫描本地媒体与已挂载的 115 目录…"
            PeachPipelineSessionStore.shared.noteScanSessionActive(
                true,
                paused: false,
                source: PeachMediaSource.cloud115.rawValue,
                resumedIdentifiers: [],
                foundCount: 0,
                importAfterScan: importAfterScan,
                directoriesProcessed: 0,
                directoriesTotal: 0
            )
            do {
                let progressHandler: @Sendable (PeachScanUpdate) -> Void = { [weak self] update in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == runGeneration else { return }
                        self.enqueueScanProgress(update, runGeneration: runGeneration)
                    }
                }
                let batchHandler: @Sendable ([PeachMediaRecord]) -> Void = { [weak self] batch in
                    guard !batch.isEmpty else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == runGeneration else { return }
                        // 扫描一发现就按产物齐全实时收敛到媒体库：不齐全归未刮削，齐全的直接入已入库/待水化。
                        self.enqueueScanBatch(batch, runGeneration: runGeneration)
                    }
                }
                let preparedHandler: @Sendable (PeachCloudScanPrepared) async -> Void = { [self] prepared in
                    await MainActor.run {
                        guard self.generation == runGeneration else { return }
                        self.handleCloudScanPrepared(prepared)
                    }
                }
                let junkHandler: @Sendable (PeachJunkScanResult) async -> Void = { [self] result in
                    await MainActor.run {
                        guard self.generation == runGeneration else { return }
                        PeachJunkFileStore.shared.replace(with: result)
                        self.progress.scanJunkCandidates = result.candidates.count
                        self.progress.scanJunkCompleted = true
                    }
                }
                let scanConfig = config
                // 强制把整段扫描调度到无 MainActor 继承的独立任务：即使系统把文件/网络回调派回主线程，
                // 也不会占住主线程；界面只通过显式的 progressHandler 接收节流后的状态。
                let scanTask = Task.detached(priority: .utility) {
                    try await PeachMediaScanner.shared.scan(config: scanConfig, progress: progressHandler, onBatch: batchHandler, onCloudPrepared: preparedHandler, onJunkResults: junkHandler, forceFullScan: forceFullScan)
                }
                records = try await withTaskCancellationHandler {
                    try await scanTask.value
                } onCancel: {
                    scanTask.cancel()
                }
                flushScanBatch(runGeneration: runGeneration)
            } catch {
                flushScanBatch(runGeneration: runGeneration)
                let cancelled = Task.isCancelled || ((error as? PeachError)?.isCancellation ?? false)
                let checkpointURL = PeachPaths.databaseFile("scan-checkpoint-115.json")
                let checkpointSaved = FileManager.default.fileExists(atPath: checkpointURL.path)
                let dirs = progress.scanDirectories
                let total = max(progress.scanTotal, progress.scanDiscoveredDirectories, dirs)
                if checkpointSaved {
                    // 取消/限流/登录失效：保留断点与会话，任务卡进入“已暂停”，点“继续”直接从断点续扫。
                    PeachPipelineSessionStore.shared.noteScanSessionActive(
                        true,
                        paused: true,
                        source: PeachMediaSource.cloud115.rawValue,
                        resumedIdentifiers: [],
                        foundCount: progress.scanFound,
                        importAfterScan: importAfterScan,
                        directoriesProcessed: dirs,
                        directoriesTotal: total
                    )
                    let message = cancelled
                        ? "扫描已暂停：已扫描 \(dirs)/\(max(total, 1)) · 视频 \(progress.scanFound) 条，断点已保存，点「继续」从断点续扫"
                        : "扫描中断：\(error.localizedDescription)；已保存断点（已扫描 \(dirs)/\(max(total, 1))），点「继续」续扫"
                    PeachLog("扫描\(cancelled ? "暂停" : "中断")：断点已保留，已扫描目录=\(dirs)/\(total) 视频=\(progress.scanFound) 未刮削=\(PeachLibraryStore.shared.unscrapedItems.count)")
                    setProgress(state: cancelled ? "cancelled" : "failed", message: message)
                } else {
                    PeachPipelineSessionStore.shared.clearScanSession()
                    setProgress(state: cancelled ? "cancelled" : "failed", message: cancelled ? "扫描已停止" : "扫描失败：\(error.localizedDescription)")
                }
                return
            }
            if Task.isCancelled {
                flushScanBatch(runGeneration: runGeneration)
                let dirs = progress.scanDirectories
                let total = max(progress.scanTotal, progress.scanDiscoveredDirectories, dirs)
                let checkpointSaved = FileManager.default.fileExists(atPath: PeachPaths.databaseFile("scan-checkpoint-115.json").path)
                if checkpointSaved {
                    PeachPipelineSessionStore.shared.noteScanSessionActive(
                        true,
                        paused: true,
                        source: PeachMediaSource.cloud115.rawValue,
                        resumedIdentifiers: [],
                        foundCount: progress.scanFound,
                        importAfterScan: importAfterScan,
                        directoriesProcessed: dirs,
                        directoriesTotal: total
                    )
                    setProgress(state: "cancelled", message: "扫描已暂停：已扫描 \(dirs)/\(max(total, 1)) · 视频 \(progress.scanFound) 条，断点已保存，点「继续」从断点续扫")
                } else {
                    PeachPipelineSessionStore.shared.clearScanSession()
                    setProgress(state: "cancelled", message: "扫描已停止")
                }
                return
            }
            // 最终一批按完整扫描结果再收敛一次，保证父目录/同番号子目录的产物判定修正能落到媒体库。
            let store = PeachLibraryStore.shared
            let result = store.upsertScanResults(records: records, immediateSave: false)
            store.flushSaveAsync()
            progress.scanFound = records.count
            progress.scanTotal = max(progress.scanTotal, records.isEmpty ? 0 : progress.scanTotal)
            progress.scanArtifactsReady = records.filter(\.scanArtifactsComplete).count
            progress.importedCount = result.ready
            progress.importedReadyCount = result.ready
            progress.importedPendingCount = result.pending
            progress.completed = result.imported + result.pending
            progress.total = result.imported + result.pending
            progress.elapsed = elapsed
            PeachPipelineSessionStore.shared.clearScanSession()
            let writtenTotal = result.imported + result.pending

            if importAfterScan {
                progress.message = "扫描完成，正在写入媒体库（\(records.count) 条）…"
                progress.elapsed = elapsed
                PeachLog("扫描完成 records=\(records.count)")
                // 入库后立即由独立的入库读取阶段高并发读取 115 NFO（内存解析），封面/剧照在线直读，不进在线刮削队列。
                let hydrationSummary = await hydrateImportedReadyItemsIfNeeded(config: config)
                let remaining = max(0, hydrationSummary.attempted - hydrationSummary.hydrated - hydrationSummary.failed)
                if let fatal = hydrationSummary.fatalMessage {
                    var next = progress
                    next.state = "pendingAction"
                    next.operation = "入库读取"
                    next.message = "扫描并入库已暂停：\(fatal)；已读取 115 产物 \(hydrationSummary.hydrated)/\(hydrationSummary.attempted) 条 · 失败 \(hydrationSummary.failed) 条 · 剩余 \(remaining) 条保留待读，稍后点「入库」重试"
                    next.elapsed = elapsed
                    progress = next
                    PeachLog("扫描并入库读取暂停（致命错误）：\(fatal) 已读取=\(hydrationSummary.hydrated)/\(hydrationSummary.attempted) 失败=\(hydrationSummary.failed)")
                    return
                }
                if hydrationSummary.cancelled || Task.isCancelled {
                    var next = progress
                    next.state = "cancelled"
                    next.operation = "入库读取"
                    next.message = "入库已暂停：已读取 115 产物 \(hydrationSummary.hydrated)/\(hydrationSummary.attempted) 条 · 失败 \(hydrationSummary.failed) 条 · 剩余 \(remaining) 条保留待读，点「继续」或「入库」重试"
                    next.elapsed = elapsed
                    progress = next
                    PeachLog("扫描并入库读取暂停：已读取=\(hydrationSummary.hydrated)/\(hydrationSummary.attempted) 失败=\(hydrationSummary.failed) 剩余=\(remaining) 库内待读=\(store.hydrationItems.count)")
                    return
                }
                if !scrape {
                    var next = progress
                    next.state = hydrationSummary.failed == 0 ? "success" : "pendingAction"
                    next.operation = "入库"
                    next.importedCount = store.importedItems.count
                    next.importedPendingCount = store.unscrapedItems.count
                    next.importedReadyCount = result.ready
                    if hydrationSummary.attempted == 0 {
                        next.total = 0
                        next.completed = 0
                        next.failed = 0
                        next.message = "扫描并入库完成：写入媒体库 \(writtenTotal) 条（\(result.ready) 条已有产物直接入库 · \(result.pending) 条待刮削）"
                    } else {
                        next.message = "扫描并入库完成：写入媒体库 \(writtenTotal) 条（\(result.ready) 条已有产物直接入库 · \(result.pending) 条待刮削）；115 产物读取 \(hydrationSummary.hydrated)/\(hydrationSummary.attempted) 条（失败 \(hydrationSummary.failed) 条，封面/剧照在线直读不落盘）"
                    }
                    next.elapsed = elapsed
                    progress = next
                    PeachLog("扫描入库完成 records=\(records.count) ready=\(result.ready) pending=\(result.pending) 115读取=\(hydrationSummary.hydrated)/\(hydrationSummary.attempted) failed=\(hydrationSummary.failed) unscraped=\(store.unscrapedItems.count) 待读=\(store.hydrationItems.count)")
                    return
                }
            } else {
                PeachScanInboxStore.shared.replace(records: records)
                var next = progress
                next.state = "success"
                next.operation = "扫描"
                next.completed = records.count
                next.total = records.count
                next.scanInboxCount = records.count
                next.importedCount = result.ready
                next.importedReadyCount = result.ready
                next.importedPendingCount = result.pending
                next.message = "扫描完成：共 \(records.count) 条候选（\(progress.scanArtifactsReady) 条已有产物可直入入库 · \(max(0, records.count - progress.scanArtifactsReady)) 条待刮削）；点「入库」写入媒体库"
                progress = next
                PeachLog("扫描暂存完成 records=\(records.count) ready=\(progress.scanArtifactsReady) unscraped=\(PeachLibraryStore.shared.unscrapedItems.count)")
                return
            }
        }

        guard scrape else { return }

        let checkpointStore = PeachScrapeCheckpointStore.shared
        var resumedCheckpoint: PeachScrapeCheckpoint?
        switch scrapeResumePolicy {
        case .any:
            resumedCheckpoint = checkpointStore.load()
        case .matching:
            resumedCheckpoint = checkpointStore.loadMatching(mode: scrapeMode, forceFresh: forceFresh)
        case .fresh, .disabled:
            resumedCheckpoint = nil
        }
        var effectiveMode = scrapeMode
        var effectiveForceFresh = forceFresh
        let effectiveRecordIDs = scrapeRecordIDs
        if let checkpoint = resumedCheckpoint {
            effectiveMode = checkpoint.mode
            effectiveForceFresh = checkpoint.forceFresh
        }
        if effectiveForceFresh && !forceFresh {
            PeachScraperCooldownCenter.shared.resetAll()
            PeachScrapeCacheStore.shared.clear()
            Peach115MetadataReader.shared.clearCache()
        }

        var pending: [PeachMediaRecord] = []
        var queue: PeachScrapeQueueState
        var resumed = false
        if let checkpoint = resumedCheckpoint {
            var recordByID: [String: PeachMediaRecord] = [:]
            recordByID.reserveCapacity(PeachLibraryStore.shared.items.count)
            for item in PeachLibraryStore.shared.items { recordByID[item.record.id] = item.record }
            var missing = 0
            var skippedHydration = 0
            for id in checkpoint.pendingIDs {
                if let record = recordByID[id] {
                    // 旧版本刮削断点可能混入「已入库待读 115 产物」条目：这些条目归「入库」并发读取，不在刮削队列重跑。
                    if let item = PeachLibraryStore.shared.item(for: id), item.status == .scraped, item.needsMetadataHydration {
                        skippedHydration += 1
                        continue
                    }
                    pending.append(record)
                } else {
                    missing += 1
                }
            }
            if skippedHydration > 0 {
                PeachLog("刮削断点续接：跳过已入库待读 115 产物 \(skippedHydration) 条（由「入库」并发读取，不进在线刮削）")
            }
            let completedStart = max(0, checkpoint.completed)
            let failedStart = max(0, checkpoint.failed)
            let existingStart = max(0, checkpoint.existing)
            queue = PeachScrapeQueueState(
                pendingIDs: pending.map(\.id),
                total: max(completedStart + pending.count, completedStart),
                completed: completedStart,
                failed: failedStart,
                existing: existingStart
            )
            resumed = true
            PeachLog("刮削断点续接：模式=\(effectiveMode) 已完成=\(completedStart) 失败=\(failedStart) 剩余=\(pending.count) 缺失跳过=\(missing) 总进度=\(queue.total)")
            if pending.isEmpty {
                checkpointStore.clear()
                PeachPipelineSessionStore.shared.clearScrapeSession()
                let state = (failedStart > 0 || missing > 0) ? "pendingAction" : "success"
                setProgress(state: state, operation: "刮削元数据", message: "上次刮削断点已全部处理完（完成 \(completedStart) 条 · 失败 \(failedStart) 条），无剩余任务", total: completedStart)
                return
            }
        } else {
            if let explicitRecords {
                pending = explicitRecords
            } else {
                var seen = Set<String>()
                pending = []
                // 在线刮削只处理未刮削/失败条目；产物齐全已入库的待读条目由「入库」并发读取 115 产物，不进此队列。
                for item in PeachLibraryStore.shared.unscrapedItems where seen.insert(item.record.id).inserted {
                    pending.append(item.record)
                }
            }
            if pending.isEmpty {
                if scrapeResumePolicy == .fresh { checkpointStore.clear() }
                setProgress(state: "pendingAction", operation: "刮削元数据", message: "没有可刮削的原始记录，请先执行扫描与入库", total: 0)
                return
            }
            queue = PeachScrapeQueueState(pendingIDs: pending.map(\.id), total: pending.count)
        }

        progress.operation = "刮削元数据"
        progress.completed = queue.completed
        progress.total = queue.total
        progress.failed = queue.failed
        progress.existing = queue.existing
        progress.state = "scraping"
        progress.message = resumed
            ? "从断点继续刮削：已完成 \(queue.completed)/\(queue.total)，剩余 \(pending.count) 条…"
            : "开始刮削 \(pending.count) 条未入库媒体（在线源；已入库条目读取 115 产物请点「入库」）…"
        PeachLog("刮削队列启动：待处理 \(pending.count) 条 · 配置并发 \(config.maxConcurrent <= 1 ? 1 : min(Self.scrapeWorkerCeiling, config.maxConcurrent)) 路 · 内存画像 \(PeachMemoryGovernor.shared.snapshot.scrapeConcurrency) 路 · 单条源窗口 \(PeachMetadataScraper.sourceConcurrency) · 自动批量不启用浏览器回退")
        lastSessionPersistAt = Date()

        let shouldPersistCheckpoint = scrapeResumePolicy != .disabled
        if shouldPersistCheckpoint {
            activeScrapeQueue = queue
            activeScrapeMode = effectiveMode
            activeScrapeForceFresh = effectiveForceFresh
            activeScrapeRecordIDs = effectiveRecordIDs
            activeScrapeCreatedAt = resumedCheckpoint?.createdAt ?? Date()
            lastScrapeCheckpointAt = .distantPast
            lastScrapeCheckpointApplied = -1
            persistScrapeCheckpoint(force: true)
        } else {
            activeScrapeQueue = nil
        }
        PeachPipelineSessionStore.shared.noteScrapeSessionActive(
            true,
            paused: false,
            completed: queue.completed,
            total: queue.total,
            mode: effectiveMode,
            forceFresh: effectiveForceFresh,
            recordIDs: effectiveRecordIDs
        )

        let artifactConfig = config.artifactConfig
        // 扫描判定齐全（scanArtifactsComplete=true）的条目用最近一次扫描的目录条目快照（含产物 pickcode）水化，
        // 不再逐条复列 115；快照缺目录时由 Peach115MetadataReader 自动回退远端列举。
        if !effectiveForceFresh {
            let snapshotEntries = await Task.detached(priority: .utility) {
                PeachMediaScanner.loadCachedDirectoryEntries()
            }.value
            if !snapshotEntries.isEmpty {
                let seeded = Peach115MetadataReader.shared.seedDirectorySnapshots(snapshotEntries)
                PeachLog("115 刮削快照：载入 \(seeded) 个目录条目缓存（含产物 pickcode），扫描判定齐全的条目水化不再复列 115")
            }
        }
        var cancelledDuringGroup = Task.isCancelled
        if !cancelledDuringGroup {
            // 用非结构化工作任务 + AsyncStream 收集结果，停止时 onCancel 只 finish 流就立即返回 UI，
            // 不再让 TaskGroup 的隐式作用域等待慢源/慢网络自然结束；也不存在跨栈帧 operationGroup.cancelAll 崩溃。
            // 无界缓冲避免 12 路并发同时完成时 bufferingNewest 丢结果导致 active 计数无法归零。
        let (outcomeStream, outcomeContinuation) = AsyncStream<ProcessOutcome>.makeStream(bufferingPolicy: .unbounded)
            var workers: [Task<Void, Never>] = []
            var nextIndex = 0
            var active = 0
            var allLaunched = false

            func launchWorkersIfNeeded() {
                let memoryLimit = PeachMemoryGovernor.shared.snapshot.scrapeConcurrency
                let configuredLimit = config.maxConcurrent <= 1 ? 1 : min(Self.scrapeWorkerCeiling, config.maxConcurrent)
                let workerLimit = max(1, min(configuredLimit, memoryLimit))
                if active == 0 { PeachMemoryGovernor.shared.resetObservedStillsBytes() }
                while active < workerLimit && nextIndex < pending.count {
                    let record = pending[nextIndex]
                    nextIndex += 1
                    active += 1
                    workers.append(Task.detached(priority: .utility) {
                        let outcome = await Self.process(record: record, config: config, artifactConfig: artifactConfig, forceFresh: effectiveForceFresh)
                        outcomeContinuation.yield(outcome)
                    })
                }
                allLaunched = nextIndex >= pending.count
                if allLaunched && active == 0 { outcomeContinuation.finish() }
            }

            if Task.isCancelled {
                cancelledDuringGroup = true
                outcomeContinuation.finish()
            } else {
                launchWorkersIfNeeded()
                await withTaskCancellationHandler(operation: {
                    for await outcome in outcomeStream {
                        if Task.isCancelled {
                            cancelledDuringGroup = true
                            break
                        }
                        active -= 1
                        if outcome.cancelled {
                            // 父任务未取消却拿到取消结果：按已完成处理，避免队列空转、总数对不上。
                            launchWorkersIfNeeded()
                            continue
                        }
                        self.apply(outcome, config: config)
                        queue.markApplied(id: outcome.record.id, failed: outcome.status != .scraped, existing: outcome.existing)
                        if shouldPersistCheckpoint {
                            self.activeScrapeQueue = queue
                            self.persistScrapeCheckpoint(force: false)
                        }
                        if Date().timeIntervalSince(self.lastSessionPersistAt) >= 1.0 {
                            self.lastSessionPersistAt = Date()
                            PeachPipelineSessionStore.shared.noteScrapeSessionActive(
                                true,
                                paused: false,
                                completed: queue.completed,
                                total: queue.total,
                                mode: effectiveMode,
                                forceFresh: effectiveForceFresh,
                                recordIDs: effectiveRecordIDs
                            )
                        }
                        launchWorkersIfNeeded()
                        if allLaunched && active == 0 {
                            outcomeContinuation.finish()
                            break
                        }
                        if Task.isCancelled {
                            cancelledDuringGroup = true
                            break
                        }
                    }
                }, onCancel: {
                    // 只结束 AsyncStream（线程安全、可跨栈帧）；绝不在这里触碰任何 TaskGroup。
                    outcomeContinuation.finish()
                })
            }
            if Task.isCancelled || cancelledDuringGroup {
                cancelledDuringGroup = true
                workers.forEach { $0.cancel() }
            }
            if allLaunched && active == 0 { outcomeContinuation.finish() }
        }

        progress.elapsed = elapsed
        PeachLibraryStore.shared.flushSaveAsync()
        if Task.isCancelled || cancelledDuringGroup {
            if shouldPersistCheckpoint {
                activeScrapeQueue = queue
                persistScrapeCheckpoint(force: true)
            }
            PeachPipelineSessionStore.shared.noteScrapeSessionActive(
                true,
                paused: true,
                completed: queue.completed,
                total: queue.total,
                mode: effectiveMode,
                forceFresh: effectiveForceFresh,
                recordIDs: effectiveRecordIDs
            )
            clearActiveScrapeState()
            let remaining = max(0, queue.total - queue.completed)
            setProgress(state: "cancelled", message: "刮削已暂停：已完成 \(queue.completed)/\(queue.total) · 失败 \(queue.failed) · 剩余 \(remaining) 条，断点已保存，点「继续」从断点续刮")
            PeachLog("刮削暂停：断点已保存，已完成=\(queue.completed)/\(queue.total) 失败=\(queue.failed) 剩余=\(remaining) 模式=\(effectiveMode)")
            return
        }
        PeachPipelineSessionStore.shared.clearScrapeSession()
        if shouldPersistCheckpoint { checkpointStore.clear() }
        clearActiveScrapeState()
        progress.completed = queue.completed
        progress.total = queue.total
        progress.failed = queue.failed
        progress.existing = queue.existing
        let failed = queue.failed
        let uploads = Peach115UploadCoordinator.shared
        let syncSummary = "115 同步：待传 \(uploads.pendingCount) · 上传中 \(uploads.uploadingCount) · 已完成 \(uploads.completedCount) · 失败 \(uploads.failedCount)"
        let message = failed == 0
            ? "刮削完成，共处理 \(queue.completed) 条（已有产物 \(queue.existing) 条）；\(syncSummary)"
            : "刮削完成，\(queue.completed) 条中 \(failed) 条失败，可稍后重试；\(syncSummary)"
        setProgress(state: failed == 0 ? "success" : "pendingAction", message: message)
        PeachLog("流水线完成 completed=\(progress.completed) failed=\(failed) existing=\(progress.existing)")
    }

    private func apply(_ outcome: ProcessOutcome, config: PeachPipelineConfig) {
        progress.completed += 1
        if outcome.status == .scraped {
            let posterPath = outcome.bundle?.files.first(where: { $0.kind == .poster })?.path ?? ""
            let nfoPath = outcome.bundle?.files.first(where: { $0.kind == .nfo })?.path ?? ""
            PeachLibraryStore.shared.upsert(
                record: outcome.record,
                metadata: outcome.metadata,
                status: .scraped,
                lastError: "",
                localPosterPath: posterPath,
                localNfoPath: nfoPath
            )
            PeachLibraryStore.shared.markHydrated(recordID: outcome.record.id)
            if outcome.existing { progress.existing += 1 }
            // 本地已有产物（可能上次在线刮削后落盘但上传未完成/中断）也要入同步队列；
            // 上传协调器会按目标目录同名跳过，不会重复上传。仅当产物本身是从 115 远端读回时无需再上传。
            let cameFromRemoteArtifacts = outcome.metadata.sourceName.hasPrefix("115 已有刮削产物")
            var syncNote = ""
            if config.autoUploadArtifacts, outcome.record.source == .cloud115, !cameFromRemoteArtifacts, let bundle = outcome.bundle, !bundle.files.isEmpty {
                if Peach115UploadCoordinator.shared.enqueue(record: outcome.record, code: bundle.code, artifactFiles: bundle.files) != nil {
                    syncNote = " · 已进入 115 同步队列"
                } else {
                    syncNote = " · 115 同步未入队（检查上传开关/账号）"
                    PeachLog("115 自动同步未入队 code=\(bundle.code) files=\(bundle.files.count)")
                }
            } else if cameFromRemoteArtifacts {
                syncNote = " · 115 已有产物，无需重复上传"
            }
            let code = outcome.metadata.normalizedNumber.isEmpty ? (outcome.bundle?.code ?? outcome.record.name) : outcome.metadata.normalizedNumber
            progress.message = "\(outcome.existing ? "已有产物" : "刮削完成") \(code)（\(progress.completed)/\(progress.total)）\(syncNote)"
        } else {
            let reason = outcome.errorMessage.replacingOccurrences(of: "\n", with: " ")
            PeachLog("刮削条目失败 name=\(outcome.record.name) error=\(reason.prefix(160))")
            // 扫描阶段已直接计入入库的条目：远端水化失败时保留已入库状态，只记录错误，不退化成未刮削。
            if let existing = PeachLibraryStore.shared.item(for: outcome.record.id), existing.status == .scraped {
                PeachLibraryStore.shared.markHydrationFailure(recordID: outcome.record.id, message: outcome.errorMessage)
                progress.failed += 1
                progress.message = "\(outcome.record.name) 已有产物读取失败：\(outcome.errorMessage)（保留入库状态，稍后可重新刮削）"
            } else {
                PeachLibraryStore.shared.upsert(record: outcome.record, status: .failed, lastError: outcome.errorMessage)
                progress.failed += 1
                progress.message = "\(outcome.record.name) 失败：\(outcome.errorMessage)（\(progress.completed)/\(progress.total)）"
            }
        }
        progress.elapsed = elapsed
    }

    // MARK: - 单条处理（后台并发单元）

    private nonisolated static func process(record: PeachMediaRecord, config: PeachPipelineConfig, artifactConfig: PeachArtifactConfig, forceFresh: Bool = false) async -> ProcessOutcome {
        if Task.isCancelled { return cancelledOutcome(record: record) }
        let reader = Peach115MetadataReader.shared
        let artifacts = PeachScrapeArtifacts.shared

        // 1. 本地已有完整产物优先复用（对齐 5.1：先本地后远端，避免重复下载远端与在线刮削）。
        // forceFresh（一键重新刮削/手动重试）必须绕过本地与 115 远端复用，真的请求在线源。
        if !forceFresh {
            if let local = reader.metadataFromLocalArtifacts(for: record, config: artifactConfig) {
                let code = artifacts.codeForMetadata(local, record: record) ?? local.normalizedNumber
                let bundle = reader.localBundle(for: record, config: artifactConfig)
                return ProcessOutcome(record: record, metadata: local, status: .scraped, existing: true, bundle: bundle ?? PeachArtifactBundle(code: code, directoryPath: artifacts.artifactsDirectory(forCode: code).path, files: []), errorMessage: "")
            }
        }

        // 2. 115 远端已有完整 NFO/封面/剧照：只把 NFO 下载到内存解析元数据，封面/剧照登记 mom115:// 在线地址（不落盘）；
        // 不齐全返回 nil 再去在线刮削；取消/登录失效/115 限流冷却向上抛，不拿在线源硬顶。
        // 扫描阶段已判定 scanArtifactsComplete=false 的记录不再复列 115（直接在线刮削，省掉逐条目录请求）；
        // scanArtifactsComplete=true 的记录优先用扫描目录条目快照里的 pickcode 读取，缺快照才回退远端列目录。
        if Peach115ArtifactHydrationPolicy.shouldReadRemoteArtifacts(for: record, forceFresh: forceFresh) {
            do {
                if let remote = try await reader.onlineMetadataFrom115(for: record, config: artifactConfig) {
                    try Task.checkCancellation()
                    return ProcessOutcome(record: record, metadata: remote, status: .scraped, existing: true, bundle: nil, errorMessage: "")
                }
            } catch is CancellationError {
                return cancelledOutcome(record: record)
            } catch let peach as PeachError {
                if peach.isCancellation || Task.isCancelled { return cancelledOutcome(record: record) }
                let message = peach.localizedDescription
                if peach.isAuth || message.contains("登录") {
                    return ProcessOutcome(record: record, metadata: PeachMediaMetadata(), status: .failed, existing: false, bundle: nil, errorMessage: "115 登录状态失效，已暂停本条：\(message)")
                }
                if message.contains("冷却") || message.contains("风控") || message.contains("频率限制") {
                    return ProcessOutcome(record: record, metadata: PeachMediaMetadata(), status: .failed, existing: false, bundle: nil, errorMessage: "115 限流/冷却中，已暂停本条：\(message)")
                }
                // 其它非致命错误（例如目录临时不可读）按原逻辑交给在线刮削补齐。
                PeachLog("115 已有产物读取一般失败，回退在线刮削 record=\(record.id) error=\(message)")
            } catch {
                if Task.isCancelled { return cancelledOutcome(record: record) }
                PeachLog("115 已有产物读取异常，回退在线刮削 record=\(record.id) error=\(error.localizedDescription)")
            }
        } else if !forceFresh, record.source == .cloud115, !record.scanArtifactsComplete {
            PeachLog(Peach115ArtifactHydrationPolicy.skipLogMessage(for: record))
        }
        if Task.isCancelled { return cancelledOutcome(record: record) }

        // 3. 在线番号链刮削。
        guard let code = artifacts.codeForMetadata(PeachMediaMetadata(), record: record) else {
            return ProcessOutcome(record: record, metadata: PeachMediaMetadata(), status: .failed, existing: false, bundle: nil, errorMessage: "无法从文件名识别番号")
        }
        do {
            var result = try await PeachMetadataScraper.shared.scrape(code: code, evidence: record.name, forceFresh: forceFresh)
            try Task.checkCancellation()
            guard result.complete else {
                return ProcessOutcome(record: record, metadata: result.metadata, status: .failed, existing: false, bundle: nil, errorMessage: "刮削结果不完整（缺少标题、演员、发行日或年份之一），未标记为已刮削")
            }
            func prepareScrapedMetadata(_ source: PeachMediaMetadata) throws -> PeachMediaMetadata {
                var prepared = source
                if prepared.normalizedNumber.isEmpty { prepared.normalizedNumber = code }
                if !prepared.actorNames.isEmpty {
                    let avatars = PeachActressService.shared.resolveActorAvatars(names: prepared.actorNames)
                    try Task.checkCancellation()
                    for (name, url) in avatars where !url.isEmpty {
                        if prepared.actorAvatarURLStrings[name] == nil { prepared.actorAvatarURLStrings[name] = url }
                    }
                }
                return prepared
            }
            var metadata = try prepareScrapedMetadata(result.metadata)
            var bundle = try await artifacts.writeArtifacts(metadata: metadata, record: record, config: artifactConfig)
            try Task.checkCancellation()
            var missing = artifacts.missingRequiredArtifactLabels(bundle: bundle, config: artifactConfig)
            if !missing.isEmpty && result.earlyStopped {
                // 首轮因“提前收尾”提前取消了部分来源：产物仍缺时关闭早停，回源合并全部来源再落盘一次。
                PeachLog("刮削产物不完整 code=\(code) 缺=\(missing.joined(separator: "/"))，回退全源补齐（关闭提前收尾）")
                let fullResult = try await PeachMetadataScraper.shared.scrape(code: code, evidence: record.name, forceFresh: forceFresh, allowEarlyStop: false)
                try Task.checkCancellation()
                guard fullResult.complete else {
                    return ProcessOutcome(record: record, metadata: fullResult.metadata, status: .failed, existing: false, bundle: nil, errorMessage: "刮削全源补齐后核心元数据仍不完整（缺少标题、演员、发行日或年份之一），未标记为已刮削")
                }
                let fullMetadata = try prepareScrapedMetadata(fullResult.metadata)
                let fullBundle = try await artifacts.writeArtifacts(metadata: fullMetadata, record: record, config: artifactConfig)
                try Task.checkCancellation()
                let fullMissing = artifacts.missingRequiredArtifactLabels(bundle: fullBundle, config: artifactConfig)
                if fullMissing.isEmpty {
                    result = fullResult
                    metadata = fullMetadata
                    bundle = fullBundle
                    missing = []
                } else {
                    PeachLog("刮削全源补齐后仍缺产物 code=\(code) 缺=\(fullMissing.joined(separator: "/"))")
                    missing = fullMissing
                }
            }
            guard missing.isEmpty else {
                throw PeachScrapeFailure.transient("刮削产物不完整（缺 \(missing.joined(separator: "/"))），未标记为已刮削")
            }
            return ProcessOutcome(record: record, metadata: metadata, status: .scraped, existing: false, bundle: bundle, errorMessage: "")
        } catch let failure as PeachScrapeFailure {
            if failure.isCancellation || Task.isCancelled { return cancelledOutcome(record: record) }
            return ProcessOutcome(record: record, metadata: PeachMediaMetadata(), status: .failed, existing: false, bundle: nil, errorMessage: failure.localizedDescription)
        } catch let peach as PeachError {
            if peach.isCancellation || Task.isCancelled { return cancelledOutcome(record: record) }
            return ProcessOutcome(record: record, metadata: PeachMediaMetadata(), status: .failed, existing: false, bundle: nil, errorMessage: peach.localizedDescription)
        } catch is CancellationError {
            return cancelledOutcome(record: record)
        } catch {
            if Task.isCancelled { return cancelledOutcome(record: record) }
            return ProcessOutcome(record: record, metadata: PeachMediaMetadata(), status: .failed, existing: false, bundle: nil, errorMessage: error.localizedDescription)
        }
    }
}
