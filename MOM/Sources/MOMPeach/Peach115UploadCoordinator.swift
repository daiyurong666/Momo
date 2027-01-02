import Foundation
import Combine

/// 刮削产物上传初始化节流器：115 的 `sampleinitupload.php` 对突发初始化敏感，
/// 早期 3 任务 × 3 文件并发把 63 次初始化压进 16 秒，直接触发 405/429。
/// 现在与文件级多通道并发配合：初始化走 2 条车道（每条间隔 1.5 秒，合计约 1.3 次/秒），
/// 同目录的可复用票据被跨文件、跨任务共享，绝大多数文件不再触发初始化；一旦 405/429 仍全局冷却 120 秒自动续传。
public actor Peach115ArtifactUploadPacer {
    public static let shared = Peach115ArtifactUploadPacer()
    public static let initGap: TimeInterval = Peach115UploadPolicy.initLaneGap
    public static let rateLimitPause: TimeInterval = Peach115UploadPolicy.rateLimitPause

    private let laneCount: Int
    private let minimumGap: TimeInterval
    private let pauseSeconds: TimeInterval
    private var nextSlots: [TimeInterval]
    private var cooldownUntil: TimeInterval = 0

    public init(gap: TimeInterval = Peach115ArtifactUploadPacer.initGap,
                pauseSeconds: TimeInterval = Peach115ArtifactUploadPacer.rateLimitPause,
                lanes: Int = Peach115UploadPolicy.maximumInitLanes) {
        let count = max(1, lanes)
        self.laneCount = count
        self.minimumGap = max(0, gap)
        self.pauseSeconds = max(0, pauseSeconds)
        self.nextSlots = Array(repeating: 0, count: count)
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// 取得一次全局上传初始化名额：多条车道并行排队，每条车道独立间隔，可被 Task 取消打断。
    public func acquireInitSlot() async throws {
        while true {
            try Task.checkCancellation()
            let current = now()
            var lane = 0
            var earliest = TimeInterval.greatestFiniteMagnitude
            for index in 0..<laneCount {
                let candidate = max(nextSlots[index], cooldownUntil)
                if candidate < earliest {
                    earliest = candidate
                    lane = index
                    if candidate <= current + 0.001 { break }
                }
            }
            let target = max(current, max(earliest, cooldownUntil))
            let wait = target - current
            if wait <= 0.001 {
                nextSlots[lane] = current + minimumGap
                return
            }
            let slice = min(max(wait, 0.05), 0.25)
            try await Task.sleep(nanoseconds: UInt64(slice * 1_000_000_000))
        }
    }

    /// 记录一次 405/429，进入全局冷却并返回需要等待的秒数。
    public func noteRateLimited() -> TimeInterval {
        let current = now()
        let until = current + pauseSeconds
        cooldownUntil = max(cooldownUntil, until)
        nextSlots = nextSlots.map { max($0, cooldownUntil) }
        return max(0, cooldownUntil - current)
    }

    public func noteSuccess() {
        if now() >= cooldownUntil { cooldownUntil = 0 }
    }

    public var cooldownRemaining: TimeInterval {
        max(0, cooldownUntil - now())
    }
}

/// 跨任务/跨文件共享的 115 票据池：按 账号 + 目标目录 缓存可复用票据；
/// 可复用票据按 `keyPrefix + fileName` 并发写同目录不同文件，避免每个文件都重复 init。
private actor PeachUploadTicketStore {
    private struct Key: Hashable {
        let accountID: String
        let directoryID: String
    }

    private var entries: [Key: Peach115UploadTicket] = [:]

    func reusableTicket(accountID: String, directoryID: String) -> Peach115UploadTicket? {
        let key = Key(accountID: accountID, directoryID: directoryID)
        guard let ticket = entries[key] else { return nil }
        let age = ProcessInfo.processInfo.systemUptime - ticket.createdAt
        guard ticket.reusable, !ticket.keyPrefix.isEmpty, ticket.isValidAt,
              age >= 0, age < Peach115UploadPolicy.reusableTicketLifetime else {
            entries.removeValue(forKey: key)
            return nil
        }
        return ticket
    }

    func store(_ ticket: Peach115UploadTicket, accountID: String, directoryID: String) {
        guard ticket.reusable, !ticket.keyPrefix.isEmpty, ticket.isValidAt else { return }
        entries[Key(accountID: accountID, directoryID: directoryID)] = ticket
    }

    func invalidate(accountID: String, directoryID: String, matching createdAt: TimeInterval? = nil) {
        let key = Key(accountID: accountID, directoryID: directoryID)
        if let createdAt, let existing = entries[key], existing.createdAt != createdAt { return }
        entries.removeValue(forKey: key)
    }
}

/// 115 刮削产物上传协调器（移植 5.1 Peach115UploadCoordinator + Peach115UploadJournal：
/// 归集番号目录 → 同名跳过 → 逐文件断点 → 共享票据 → 405 熔断 → 看门狗/内存并发）。
public final class Peach115UploadCoordinator: ObservableObject, @unchecked Sendable {
    public static let shared = Peach115UploadCoordinator()

    @Published public private(set) var tasks: [PeachUploadTask] = []
    @Published public private(set) var runningIDs: Set<String> = []
    @Published public private(set) var isStopping = false
    @Published public private(set) var circuitBreakerUntil: Date?

    private let lock = PeachLock()
    private var storage: [PeachUploadTask] = []
    private let journalURL = PeachPaths.databaseFile("upload-journal-115.json")
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.hzs.mom.mompeach.upload"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = Peach115UploadPolicy.defaultChannels
        return queue
    }()
    private var running: [String: Task<Void, Never>] = [:]
    private var queuedTaskIDs = Set<String>()
    private var directoryEntriesCache: [String: [Peach115Entry]] = [:]
    private var stopRequested = false
    private let ticketLock = PeachLock()
    private let ticketStore = PeachUploadTicketStore()
    private let channelGate = Peach115UploadChannelGate(limit: Peach115UploadPolicy.defaultChannels)
    private let client = Peach115Client.shared

    /// iOS 覆盖安装/重装后容器 UUID 可能变化，journal 里旧绝对路径会变成“文件不存在”；
    /// 用路径中的 Artifacts/<CODE>/<file> 后缀拼到当前 Documents/Artifacts 下重新定位。
    private static func resolvedArtifactPath(_ path: String) -> String {
        if FileManager.default.fileExists(atPath: path) { return path }
        let components = (path as NSString).pathComponents
        guard let artifactsIndex = components.lastIndex(of: "Artifacts"), artifactsIndex + 1 < components.count else {
            return path
        }
        let relative = components[(artifactsIndex + 1)...].joined(separator: "/")
        let candidate = PeachPaths.artifactsRoot.appendingPathComponent(relative).path
        return FileManager.default.fileExists(atPath: candidate) ? candidate : path
    }

    private init() {
        if let saved = PeachJSON.load([PeachUploadTask].self, from: journalURL) {
            let normalized = saved.map { task -> PeachUploadTask in
                var fixed = task
                fixed.files = task.files.map(Self.resolvedArtifactPath)
                return fixed
            }
            storage = normalized
            tasks = normalized
            for index in storage.indices {
                let state = storage[index].state
                let message = storage[index].message
                if state == .uploading || state == .staging || state == .blocked {
                    storage[index].state = .pending
                    storage[index].message = "上次中断，已恢复为待续传"
                } else if state == .failed && (message.contains("405") || message.contains("429") || message.contains("熔断") || message.contains("频率限制")) {
                    // 旧版本把 115 上传初始化限流直接标成失败；升级后自动并回待传，按全局节流自动续传。
                    storage[index].state = .pending
                    storage[index].attempts = 0
                    storage[index].message = "限流失败已恢复为待续传"
                }
            }
            DispatchQueue.main.async { [weak self] in self?.autoResumeIfNeeded() }
        }
        PeachMemoryGovernor.shared.registerUploadQueue(queue) { [weak self] in
            self?.applyEffectiveConcurrency()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(handleMemoryWarning), name: PeachMemoryGovernor.memoryWarningDidFire, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(pipelineSettingsDidChange), name: PeachSettingsStore.pipelineDidChangeNotification, object: nil)
        DispatchQueue.main.async { [weak self] in self?.applyEffectiveConcurrency() }
    }

    @objc private func handleMemoryWarning() {
        queue.maxConcurrentOperationCount = 1
        Task { [channelGate] in await channelGate.setLimit(1) }
        mutateAll { tasks in
            for index in tasks.indices where tasks[index].state == .ready {
                if tasks[index].message.isEmpty { tasks[index].message = "内存守卫降为单路上传" }
            }
        }
    }

    @objc private func pipelineSettingsDidChange() {
        applyEffectiveConcurrency()
    }

    /// 设置页并发上限或内存守卫变化时，同步文件级通道闸门与任务队列并发。
    public func reconfigureConcurrency() {
        applyEffectiveConcurrency()
    }

    private func effectiveChannelCount() -> Int {
        let configured = PeachSettingsStore.shared.snapshot().maxUploadConcurrent
        let memoryCap = PeachMemoryGovernor.shared.snapshot.uploadConcurrency
        return Peach115UploadPolicy.effectiveChannels(configured: configured, memoryCap: memoryCap)
    }

    private func applyEffectiveConcurrency() {
        let channels = effectiveChannelCount()
        queue.maxConcurrentOperationCount = max(1, channels)
        Task { [channelGate] in await channelGate.setLimit(channels) }
    }

    public var pendingCount: Int { tasks.filter { [.pending, .staging, .ready].contains($0.state) }.count }
    public var uploadingCount: Int { tasks.filter { $0.state == .uploading }.count }
    public var completedCount: Int { tasks.filter { $0.state == .completed }.count }
    public var failedCount: Int { tasks.filter { $0.state == .failed || $0.state == .blocked }.count }

    /// 将一条已刮削记录的产物加入上传队列；同一记录已有未完成任务时合并文件列表，不重复建任务。
    @discardableResult
    public func enqueue(record: PeachMediaRecord, code: String, artifactFiles: [PeachArtifactFile]) -> String? {
        guard record.source == .cloud115, !record.directoryIdentifier.isEmpty else { return nil }
        let settings = PeachSettingsStore.shared.snapshot()
        let uploadKinds = Set(settings.artifactConfig.uploadKinds)
        let wanted = artifactFiles.filter { uploadKinds.contains($0.kind) }
        guard !wanted.isEmpty else { return nil }
        let accountID = record.accountID.isEmpty ? (Peach115AccountStore.shared.activeAccount?.id ?? "") : record.accountID
        let paths = wanted.map(\.path)

        var taskID = ""
        mutateAll { tasks in
            if let index = tasks.firstIndex(where: { $0.recordID == record.id && $0.state != .completed }) {
                var merged = Set(tasks[index].files)
                for path in paths { merged.insert(path) }
                tasks[index].files = Array(merged).sorted()
                tasks[index].state = .pending
                tasks[index].message = "已合并新产物"
                taskID = tasks[index].id
            } else {
                let task = PeachUploadTask(
                    recordID: record.id,
                    accountID: accountID,
                    code: code,
                    sourceFolderID: record.directoryIdentifier,
                    targetFolderID: record.isSTRMIndexOnly ? record.strmOriginalDirectoryID : "",
                    videoRemoteID: record.isSTRMIndexOnly ? "" : record.remoteIdentifier,
                    videoName: record.name,
                    files: paths,
                    state: .pending
                )
                tasks.append(task)
                taskID = task.id
            }
        }
        if !taskID.isEmpty {
            // 新刮削产物代表新的同步意图：自动解除此前「停止上传」状态，否则后续永远不再自动同步。
            if stopRequested {
                stopRequested = false
                isStopping = false
                PeachLog("115 同步入队：自动恢复上传队列（此前处于停止状态）")
            }
            PeachLog("115 上传任务入队 code=\(code) files=\(paths.count) task=\(taskID.prefix(8))")
            enqueueTask(taskID)
        }
        return taskID.isEmpty ? nil : taskID
    }

    public func enqueueTask(_ taskID: String) {
        guard !stopRequested else { return }
        lock.lock()
        let exists = running[taskID] != nil || queuedTaskIDs.contains(taskID)
        if !exists { queuedTaskIDs.insert(taskID) }
        lock.unlock()
        if exists { return }
        let operation = BlockOperation { [weak self] in
            guard let self else { return }
            let semaphore = DispatchSemaphore(value: 0)
            let task = Task {
                await self.process(taskID: taskID)
                semaphore.signal()
            }
            self.lock.lock()
            self.running[taskID] = task
            self.lock.unlock()
            // 阻塞当前 OperationQueue 工作线程，保证并发上限由 OperationQueue 精确控制。
            semaphore.wait()
            self.lock.lock()
            self.running.removeValue(forKey: taskID)
            self.queuedTaskIDs.remove(taskID)
            self.lock.unlock()
            // 停止后立刻点继续时旧 Operation 可能仍在队列里导致本次 enqueue 被去重；旧任务收尾后补排一次。
            if !self.stopRequested, let latest = self.currentTask(taskID), latest.state == .pending || latest.state == .ready {
                self.enqueueTask(taskID)
            }
        }
        queue.addOperation(operation)
    }

    /// 应用启动后按设置自动续传上次未完成的上传（pending / ready / 中断恢复）。
    public func autoResumeIfNeeded() {
        guard PeachSettingsStore.shared.snapshot().autoResumePendingUploads else { return }
        guard !stopRequested, !Peach115AccountStore.shared.accounts.isEmpty else { return }
        let ids = tasks.filter { [.pending, .ready].contains($0.state) }.map(\.id)
        guard !ids.isEmpty else { return }
        PeachLog("115 上传队列自动续传 \(ids.count) 项")
        ids.forEach { enqueueTask($0) }
    }

    public func resumeAll() {
        stopRequested = false
        isStopping = false
        clientClearCircuit()
        var ids: [String] = []
        mutateAll { tasks in
            for index in tasks.indices where [.pending, .staging, .ready, .failed, .blocked].contains(tasks[index].state) {
                if tasks[index].state == .failed || tasks[index].state == .blocked {
                    tasks[index].attempts = 0
                    tasks[index].message = "手动续传"
                }
                tasks[index].state = .pending
                ids.append(tasks[index].id)
            }
        }
        ids.forEach { enqueueTask($0) }
    }

    public func retry(_ taskID: String) {
        mutateTask(taskID) { task in
            task.state = .pending
            task.attempts = 0
            task.message = "手动重试"
        }
        stopRequested = false
        isStopping = false
        enqueueTask(taskID)
    }

    public func remove(_ taskID: String) {
        lock.lock()
        running[taskID]?.cancel()
        lock.unlock()
        mutateAll { tasks in tasks.removeAll { $0.id == taskID } }
        PeachWatchdog.shared.cancel(kind: "115-upload", reason: "任务移除")
    }

    public func stopAll() {
        stopRequested = true
        isStopping = true
        PeachWatchdog.shared.cancel(kind: "115-upload", reason: "用户停止上传")
        lock.lock()
        let handles = running.values
        lock.unlock()
        handles.forEach { $0.cancel() }
        mutateAll { tasks in
            for index in tasks.indices where tasks[index].state == .uploading || tasks[index].state == .staging || tasks[index].state == .pending {
                tasks[index].state = .ready
                tasks[index].message = "已停止，保留断点待续传"
            }
        }
        DispatchQueue.main.async { [weak self] in self?.isStopping = false }
    }

    public func clearCompleted() {
        mutateAll { tasks in tasks.removeAll { $0.state == .completed } }
    }

    private func clientClearCircuit() {
        ticketLock.lock()
        circuitBreakerUntil = nil
        ticketLock.unlock()
    }

    // MARK: - 单任务执行

    private func process(taskID: String) async {
        guard !Task.isCancelled else { return }
        guard let task = currentTask(taskID) else { return }
        if task.state == .completed { return }
        let watchdogID = PeachWatchdog.shared.start(
            name: "上传产物 \(task.code)",
            kind: "115-upload",
            timeout: 180,
            note: "等待开始",
            onTimeout: {
                PeachLog("115 上传看门狗：\(task.code) 超时，保留断点等待续传")
            }
        )
        DispatchQueue.main.async { [weak self] in
            var ids = self?.runningIDs ?? []
            ids.insert(taskID)
            self?.runningIDs = ids
        }
        defer {
            PeachWatchdog.shared.finish(watchdogID, note: "任务结束")
            DispatchQueue.main.async { [weak self] in
                self?.runningIDs.remove(taskID)
            }
        }
        mutateTask(taskID) { item in
            item.attempts += 1
            item.state = .staging
            item.message = "整理番号目录"
        }
        do {
            guard !Task.isCancelled else { throw PeachError.cancelled }
            let accountID = task.accountID.isEmpty ? (Peach115AccountStore.shared.activeAccount?.id ?? "") : task.accountID
            guard !accountID.isEmpty, !Peach115AccountStore.shared.cookie(for: accountID).isEmpty else {
                throw PeachError.auth("115 未登录，无法上传产物")
            }
            PeachWatchdog.shared.beat(watchdogID, note: "归集目录")
            let targetDirectory = try await organizeDirectory(taskID: taskID, accountID: accountID)
            mutateTask(taskID) { item in
                item.targetFolderID = targetDirectory
                item.state = .ready
                item.message = "上传产物"
            }
            // 上传前强制失效目标目录缓存：避免旧缓存误判“已有同名”或漏判已上传文件，导致重复上传/跳过错误。
            invalidateDirectoryCache(directoryID: targetDirectory, accountID: accountID)
            let existing = try await existingFileNames(directoryID: targetDirectory, accountID: accountID)
            guard !Task.isCancelled else { throw PeachError.cancelled }
            mutateTask(taskID) { item in
                item.state = .uploading
                item.message = "上传产物"
            }
            let freshTask = currentTask(taskID)
            let files = (freshTask?.files ?? task.files).map(Self.resolvedArtifactPath)
            let settings = PeachSettingsStore.shared.snapshot()
            let uploadKinds = Set(settings.artifactConfig.uploadKinds)
            let uploadable = files.filter { path in
                let name = URL(fileURLWithPath: path).lastPathComponent
                guard let kind = PeachArtifactBundle.kind(forFileName: name) else { return false }
                return uploadKinds.contains(kind)
            }
            var missingFiles: [String] = []
            let existingUploadable = uploadable.filter { path in
                if FileManager.default.fileExists(atPath: path) { return true }
                missingFiles.append(path)
                return false
            }
            var uploaded = 0
            var skipped = 0
            var failed: [String] = missingFiles.map { URL(fileURLWithPath: $0).lastPathComponent }
            if !missingFiles.isEmpty {
                let names = failed.prefix(3).joined(separator: "、")
                PeachLog("115 上传跳过缺失产物 code=\(task.code) count=\(missingFiles.count) names=\(names)")
            }
            // 文件级多通道并发：同一任务内 NFO/封面/剧照并行上传，跨任务共享全局通道闸门与可复用票据池。
            let channels = self.effectiveChannelCount()
            let pendingPaths = existingUploadable
            await withTaskGroup(of: (String, Result<Int, Error>).self) { group in
                var nextIndex = 0
                var inFlight = 0
                let initial = min(channels, pendingPaths.count)
                while nextIndex < initial {
                    let path = pendingPaths[nextIndex]
                    nextIndex += 1
                    inFlight += 1
                    group.addTask { [weak self] in
                        guard let self else { return (path, .failure(PeachError.message("协调器已释放"))) }
                        let name = URL(fileURLWithPath: path).lastPathComponent
                        if existing.contains(name) { return (path, .success(0)) }
                        do {
                            try Task.checkCancellation()
                            try await self.uploadOneFile(path: path, name: name, directoryID: targetDirectory, accountID: accountID)
                            return (path, .success(1))
                        } catch {
                            return (path, .failure(error))
                        }
                    }
                }
                while inFlight > 0, let (path, result) = await group.next() {
                    inFlight -= 1
                    let name = URL(fileURLWithPath: path).lastPathComponent
                    switch result {
                    case .success(let count):
                        if count == 0 { skipped += 1 } else { uploaded += 1 }
                    case .failure(let error):
                        if Task.isCancelled || error is CancellationError || (error as? PeachError)?.isCancellation == true { continue }
                        failed.append(name)
                        PeachLog("115 上传失败 code=\(task.code) file=\(name) err=\(error.localizedDescription)")
                    }
                    if Task.isCancelled || self.stopRequested {
                        group.cancelAll()
                        continue
                    }
                    mutateTask(taskID) { item in
                        item.message = "已上传 \(uploaded)，跳过同名 \(skipped)，失败 \(failed.count) · \(channels) 路并发"
                    }
                    PeachWatchdog.shared.beat(watchdogID, note: "已上传 \(uploaded) 项")
                    if nextIndex < pendingPaths.count {
                        let nextPath = pendingPaths[nextIndex]
                        nextIndex += 1
                        inFlight += 1
                        group.addTask { [weak self] in
                            guard let self else { return (nextPath, .failure(PeachError.message("协调器已释放"))) }
                            let nextName = URL(fileURLWithPath: nextPath).lastPathComponent
                            if existing.contains(nextName) { return (nextPath, .success(0)) }
                            do {
                                try Task.checkCancellation()
                                try await self.uploadOneFile(path: nextPath, name: nextName, directoryID: targetDirectory, accountID: accountID)
                                return (nextPath, .success(1))
                            } catch {
                                return (nextPath, .failure(error))
                            }
                        }
                    }
                }
            }
            if Task.isCancelled || stopRequested {
                mutateTask(taskID) { item in
                    item.state = .ready
                    item.message = "已停止，已上传 \(uploaded) 项，剩余保留断点"
                }
                return
            }
            if failed.isEmpty {
                mutateTask(taskID) { item in
                    item.state = .completed
                    item.message = "上传 \(uploaded) 项，跳过同名 \(skipped) 项"
                }
                let completedTask = currentTask(taskID)
                let finalDirectory = (completedTask?.targetFolderID.isEmpty == false) ? (completedTask?.targetFolderID ?? targetDirectory) : targetDirectory
                let artifactNames = (completedTask?.files ?? task.files).map { URL(fileURLWithPath: $0).lastPathComponent }
                let completedRecordID = completedTask?.recordID ?? task.recordID
                let completedAccountID = completedTask?.accountID ?? accountID
                let completedCode = completedTask?.code ?? task.code
                DispatchQueue.main.async {
                    PeachLibraryStore.shared.applySyncWriteback(
                        recordID: completedRecordID,
                        targetFolderID: finalDirectory,
                        code: completedCode
                    )
                    PeachSTRMIndexService.shared.applySyncWriteback(
                        recordID: completedRecordID,
                        accountID: completedAccountID,
                        code: completedCode,
                        targetFolderID: finalDirectory,
                        artifactFileNames: artifactNames
                    )
                }
                PeachLog("115 刮削产物上传完成 code=\(task.code) 上传=\(uploaded) 跳过同名=\(skipped) target=\(finalDirectory)")
            } else {
                mutateTask(taskID) { item in
                    item.state = .failed
                    item.message = "上传 \(uploaded) 项，跳过同名 \(skipped) 项，失败 \(failed.count) 项：\(failed.joined(separator: "、"))"
                }
            }
        } catch let error as PeachError where error.isCancellation {
            mutateTask(taskID) { item in
                item.state = .ready
                item.message = "已取消，保留断点"
            }
        } catch {
            if stopRequested {
                mutateTask(taskID) { item in
                    item.state = .ready
                    item.message = "已停止，保留断点待续传"
                }
            } else {
                mutateTask(taskID) { item in
                    item.state = .failed
                    item.message = error.localizedDescription
                }
            }
            PeachLog("115 上传任务失败 code=\(task.code) err=\(error.localizedDescription)")
        }
    }

    // MARK: - 目录归集（规则对齐 5.1：挂载根建番号目录；子目录直接作为目标并改名）

    private func invalidateDirectoryCache(directoryID: String, accountID: String) {
        let cacheKey = "\(accountID)|\(directoryID)"
        lock.lock()
        directoryEntriesCache.removeValue(forKey: cacheKey)
        lock.unlock()
    }

    private func organizeDirectory(taskID: String, accountID: String) async throws -> String {
        let task = currentTask(taskID)!
        if !task.targetFolderID.isEmpty {
            invalidateDirectoryCache(directoryID: task.targetFolderID, accountID: accountID)
            return task.targetFolderID
        }
        let dirID = task.sourceFolderID
        let mounts = Peach115AccountStore.shared.mounts(for: accountID)
        let isMountRoot = mounts.contains { $0.directoryID == dirID }
        var target = ""
        if isMountRoot {
            let newID = try await createOrReuseCodeDirectory(name: task.code, parentID: dirID, accountID: accountID)
            target = newID
            mutateTask(taskID) { item in item.targetFolderID = newID }
            let videoID = task.videoRemoteID
            if !videoID.isEmpty {
                do {
                    try await client.moveItems(itemIDs: [videoID], toDirectoryID: newID, accountID: accountID)
                } catch {
                    PeachLog("115 视频移入番号目录失败 code=\(task.code) err=\(error.localizedDescription)，产物仍上传到新目录")
                }
                let ext = (task.videoName as NSString).pathExtension
                let targetName = ext.isEmpty ? task.code : "\(task.code).\(ext)"
                if targetName != task.videoName {
                    do {
                        try await client.renameItem(itemID: videoID, to: targetName, accountID: accountID)
                    } catch {
                        PeachLog("115 视频改名失败 code=\(task.code) err=\(error.localizedDescription)")
                    }
                }
            }
        } else {
            target = dirID
            // 子文件夹整体归一到番号名：优先使用目录列表返回的 path 末段，已等于番号时跳过。
            if let page = try? await client.browseDirectory(cid: dirID, offset: 0, limit: 1, accountID: accountID) {
                let folderName = (page.path as NSString).lastPathComponent
                let normalizedFolder = Self.normalizedDirectoryName(folderName)
                let normalizedCode = Self.normalizedDirectoryName(task.code)
                if !normalizedCode.isEmpty && !normalizedFolder.isEmpty && normalizedFolder != normalizedCode {
                    do {
                        try await client.renameItem(itemID: dirID, to: task.code, accountID: accountID)
                        PeachLog("115 子文件夹改名 code=\(task.code) 原名=\(folderName)")
                    } catch {
                        PeachLog("115 子文件夹改名失败 code=\(task.code) err=\(error.localizedDescription)")
                    }
                }
            }
        }
        mutateTask(taskID) { item in item.targetFolderID = target }
        return target
    }

    private func createOrReuseCodeDirectory(name: String, parentID: String, accountID: String) async throws -> String {
        invalidateDirectoryCache(directoryID: parentID, accountID: accountID)
        let existing = try? await existingEntries(directoryID: parentID, accountID: accountID)
        if let match = existing?.first(where: { $0.isDirectory && Self.normalizedDirectoryName($0.name) == Self.normalizedDirectoryName(name) }) {
            return match.entryID.isEmpty ? match.name : match.entryID
        }
        let newID = try await client.createDirectory(name: name, parentID: parentID, accountID: accountID)
        let cacheKey = "\(accountID)|\(parentID)"
        lock.lock()
        if var cached = directoryEntriesCache[cacheKey] {
            cached.append(Peach115Entry(id: "\(accountID)|\(parentID)|\(newID)", entryID: newID, name: name, isDirectory: true, parentID: parentID, fileID: newID, accountID: accountID))
            directoryEntriesCache[cacheKey] = cached
        }
        lock.unlock()
        return newID
    }

    private static func normalizedDirectoryName(_ input: String) -> String {
        input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .uppercased()
    }

    private func existingEntries(directoryID: String, accountID: String) async throws -> [Peach115Entry] {
        let cacheKey = "\(accountID)|\(directoryID)"
        lock.lock()
        if let cached = directoryEntriesCache[cacheKey] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        var all: [Peach115Entry] = []
        var offset = 0
        let limit = 1000
        var guardCount = 0
        while guardCount < 200 {
            try Task.checkCancellation()
            let page = try await client.browseDirectory(cid: directoryID, offset: offset, limit: limit, accountID: accountID)
            all.append(contentsOf: page.entries)
            let received = max(0, page.receivedCount)
            if received <= 0 || page.reachedEnd || offset + received >= page.totalCount { break }
            offset += received
            guardCount += 1
        }
        lock.lock()
        directoryEntriesCache[cacheKey] = all
        lock.unlock()
        return all
    }

    private func existingFileNames(directoryID: String, accountID: String) async throws -> Set<String> {
        let entries = try await existingEntries(directoryID: directoryID, accountID: accountID)
        return Set(entries.filter { !$0.isDirectory }.map(\.name))
    }

    // MARK: - 单文件上传（init 限速/复用 + OSS 直传 + 4xx 刷票一次）

    private func uploadOneFile(path: String, name: String, directoryID: String, accountID: String) async throws {
        await channelGate.acquire()
        do {
            try Task.checkCancellation()
            let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
            guard !data.isEmpty else { throw PeachError.message("产物文件为空：\(name)") }
            var ticket: Peach115UploadTicket
            var reuse = false
            if let cached = await ticketStore.reusableTicket(accountID: accountID, directoryID: directoryID) {
                ticket = cached
                reuse = true
            } else {
                ticket = try await initTicket(fileName: name, size: UInt64(data.count), directoryID: directoryID, accountID: accountID)
                await ticketStore.store(ticket, accountID: accountID, directoryID: directoryID)
            }
            do {
                try await client.commitUpload(ticket: ticket, fileData: data, fileName: name, reuse: reuse)
                invalidateDirectoryCache(directoryID: directoryID, accountID: accountID)
            } catch let failure as Peach115UploadFailure {
                guard case .refreshTicket = failure else { throw failure }
                await ticketStore.invalidate(accountID: accountID, directoryID: directoryID, matching: ticket.createdAt)
                let refreshed = try await initTicket(fileName: name, size: UInt64(data.count), directoryID: directoryID, accountID: accountID)
                await ticketStore.store(refreshed, accountID: accountID, directoryID: directoryID)
                try await client.commitUpload(ticket: refreshed, fileData: data, fileName: name, reuse: false)
                invalidateDirectoryCache(directoryID: directoryID, accountID: accountID)
            }
            await channelGate.release()
        } catch {
            await channelGate.release()
            throw error
        }
    }

    private static func isRateLimitError(_ error: Error) -> Bool {
        if let peach = error as? PeachError, case .network(let status, _) = peach {
            return status == 405 || status == 429
        }
        let text = error.localizedDescription
        return text.contains("405") || text.contains("429") || text.contains("频率限制")
    }

    /// 全局节流 + 405/429 自动冷却续传：限流不再把文件/任务直接判死，拿到下一个初始化名额后重试同一文件。
    private func initTicket(fileName: String, size: UInt64, directoryID: String, accountID: String) async throws -> Peach115UploadTicket {
        var rateLimitAttempts = 0
        while true {
            try Task.checkCancellation()
            try await Peach115ArtifactUploadPacer.shared.acquireInitSlot()
            do {
                let ticket = try await client.prepareUpload(fileName: fileName, fileSize: size, directoryID: directoryID, accountID: accountID)
                await Peach115ArtifactUploadPacer.shared.noteSuccess()
                if rateLimitAttempts > 0 {
                    PeachLog("115 上传初始化恢复 name=\(fileName) retries=\(rateLimitAttempts)")
                }
                return ticket
            } catch {
                guard Self.isRateLimitError(error) else { throw error }
                rateLimitAttempts += 1
                let delay = await Peach115ArtifactUploadPacer.shared.noteRateLimited()
                publishCircuit(seconds: delay)
                PeachLog("115 上传初始化 405/429：全局冷却 \(Int(delay))s 后自动续传 name=\(fileName) attempt=\(rateLimitAttempts)")
            }
        }
    }

    private func publishCircuit(seconds: TimeInterval) {
        let until = Date().addingTimeInterval(seconds)
        ticketLock.lock()
        circuitBreakerUntil = until
        ticketLock.unlock()
        DispatchQueue.main.async { [weak self] in self?.circuitBreakerUntil = until }
    }

    // MARK: - 状态与日志持久化

    private func currentTask(_ id: String) -> PeachUploadTask? {
        lock.lock()
        defer { lock.unlock() }
        return storage.first { $0.id == id }
    }

    private func mutateTask(_ id: String, _ body: (inout PeachUploadTask) -> Void) {
        mutateAll { tasks in
            guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
            body(&tasks[index])
            tasks[index].updatedAt = Date()
        }
    }

    private func mutateAll(_ body: (inout [PeachUploadTask]) -> Void) {
        lock.lock()
        body(&storage)
        let snapshot = storage
        lock.unlock()
        PeachJSON.save(snapshot, to: journalURL)
        DispatchQueue.main.async { [weak self] in self?.tasks = snapshot }
    }
}

// MARK: - 产物文件名到类型的映射

public extension PeachArtifactBundle {
    static func kind(forFileName name: String) -> PeachArtifactKind? {
        let lower = name.lowercased()
        if lower.hasSuffix(".nfo") { return .nfo }
        if lower.hasSuffix(".srt") || lower.hasSuffix(".ass") || lower.hasSuffix(".vtt") { return .subtitle }
        if lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".png") || lower.hasSuffix(".webp") {
            let base = (lower as NSString).deletingPathExtension
            // code-1.jpg / code-2.jpg 这种带序号的是剧照；code.jpg 是封面。
            let pattern = "-[0-9]+$"
            if base.range(of: pattern, options: .regularExpression) != nil { return .still }
            return .poster
        }
        return nil
    }
}