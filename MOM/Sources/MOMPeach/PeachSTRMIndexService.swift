import Foundation
import Combine

// MARK: - 服务（任务中心唯一入口）

@MainActor
public final class PeachSTRMIndexService: ObservableObject {
    public static let shared = PeachSTRMIndexService()

    @Published public private(set) var state = PeachSTRMIndexState()
    @Published public private(set) var entries: [PeachSTRMIndexEntry] = []

    private let journalURL = PeachPaths.databaseFile("strm-index.json")
    private let writebackURL = PeachPaths.databaseFile("strm-writeback.json")
    private let stagingDirectory = PeachPaths.supportRoot.appendingPathComponent("STRMIndex", isDirectory: true)
    private var writebacks: [String: PeachSTRMWriteback] = [:]
    private var runTask: Task<Void, Never>?
    private var lastFailed = 0

    private init() {
        if let saved = PeachJSON.load([PeachSTRMIndexEntry].self, from: journalURL) { entries = saved }
        if let saved = PeachJSON.load([PeachSTRMWriteback].self, from: writebackURL) {
            writebacks = Dictionary(uniqueKeysWithValues: saved.map { ($0.recordID, $0) })
        }
        refreshDerivedState(preserveMessage: true)
        state.message = entries.isEmpty ? "尚未生成 STRM 索引" : "已生成 \(entries.count) 条 · 待上传 \(state.pendingUpload) 条"
    }

    public var isRunning: Bool { state.running }

    public func startGenerate() {
        launch("生成") { [self] in await self.performGenerate() }
    }

    public func startUpload() {
        launch("上传") { [self] in await self.performUpload() }
    }

    public func startGenerateAndUpload() {
        launch("生成并上传") { [self] in
            await self.performGenerate()
            if !Task.isCancelled, self.state.failed == 0 { await self.performUpload() }
        }
    }

    public func cancel() {
        runTask?.cancel()
        runTask = nil
        state.running = false
        state.operation = ""
        state.message = "STRM 索引任务已停止，已保存断点"
    }

    /// 供 115 上传协调器在任务完成后调用：写入最终目录/产物状态；只回写，不自动生成或上传 STRM。
    public func applySyncWriteback(recordID: String, accountID: String, code: String, targetFolderID: String, artifactFileNames: [String]) {
        guard !recordID.isEmpty, !targetFolderID.isEmpty else { return }
        let safe = PeachSTRMMapping.safeCode(code)
        guard !safe.isEmpty else { return }
        let wb = PeachSTRMWriteback(recordID: recordID, accountID: accountID, code: safe, targetFolderID: targetFolderID, artifactFileNames: artifactFileNames)
        writebacks[recordID] = wb
        saveWritebacks()
        refreshDerivedState(preserveMessage: true)
        PeachLog("STRM 同步结果回写：record=\(recordID.prefix(8)) code=\(safe) target=\(targetFolderID) 已回写=\(state.writtenBack)")
    }

    private func launch(_ operation: String, _ work: @escaping @MainActor () async -> Void) {
        guard !state.running else { return }
        state.running = true
        state.operation = operation
        state.message = "\(operation) STRM 索引…"
        state.completed = 0
        state.total = 0
        state.failed = 0
        runTask = Task { @MainActor [weak self] in
            await work()
            guard let self else { return }
            self.state.running = false
            self.state.operation = ""
            self.state.lastUpdated = Date()
            self.runTask = nil
        }
    }

    private func saveEntries() {
        PeachJSON.save(entries, to: journalURL)
    }

    private func saveWritebacks() {
        PeachJSON.save(Array(writebacks.values).sorted { $0.recordID < $1.recordID }, to: writebackURL)
    }

    private func refreshDerivedState(preserveMessage: Bool = false) {
        state.writtenBack = writebacks.count
        state.generated = entries.count
        state.pendingUpload = entries.filter(\.isPendingUpload).count
        state.failed = lastFailed
        state.remoteDirectoryID = PeachSettingsStore.shared.snapshot().strmRemoteDirectoryID
        if !preserveMessage {
            state.message = "已回写 \(state.writtenBack) · 已生成 \(state.generated) · 待上传 \(state.pendingUpload) · 失败 \(state.failed)"
        }
    }

    private nonisolated static func collectLocalKinds(items: [PeachLibraryItem]) -> [String: [PeachArtifactKind]] {
        var result: [String: [PeachArtifactKind]] = [:]
        let fm = FileManager.default
        for item in items where item.record.source == .cloud115 && !item.record.isSTRMIndexOnly {
            let parsed = PeachFilenameCodeRules.code(fromFileName: item.record.name)
            let code = PeachSTRMMapping.safeCode(parsed.isEmpty ? item.metadata.normalizedNumber : parsed)
            guard !code.isEmpty else { continue }
            let dir = PeachPaths.artifactsRoot.appendingPathComponent(code, isDirectory: true)
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            let kinds = names.compactMap { PeachMediaScanner.classification(for: $0, code: code, videoFileName: item.record.name) }
            if !kinds.isEmpty { result[code] = kinds }
        }
        return result
    }

    private func performGenerate() async {
        state.operation = "生成"
        state.message = "正在按同步回写结果生成 STRM 映射单…"
        let items = PeachLibraryStore.shared.items
        let tasks = Peach115UploadCoordinator.shared.tasks
        let writebackSnapshot = writebacks
        let config = PeachSettingsStore.shared.snapshot()
        let accountUIDByID = Dictionary(uniqueKeysWithValues: Peach115AccountStore.shared.accounts.map { ($0.id, $0.userID) })
        let existing = entries
        let staging = stagingDirectory
        let result: (entries: [PeachSTRMIndexEntry], stageError: String?) = await Task.detached(priority: .utility) {
            let localKinds = PeachSTRMIndexService.collectLocalKinds(items: items)
            var next = PeachSTRMIndexGenerator.buildEntries(
                items: items,
                uploadTasks: tasks,
                writebacks: writebackSnapshot,
                localKindsByCode: localKinds,
                config: config,
                accountUIDByID: accountUIDByID,
                existing: existing
            )
            if Task.isCancelled { return ([], nil) }
            do {
                next = try PeachSTRMIndexGenerator.stage(entries: next, in: staging)
                return (next, nil)
            } catch {
                return ([], error.localizedDescription)
            }
        }.value
        if Task.isCancelled { return }
        if let stageError = result.stageError {
            lastFailed = 1
            state.failed = 1
            state.message = "STRM 映射单写入本机暂存目录失败：\(stageError)"
            PeachLog("STRM 暂存失败 dir=\(stagingDirectory.path) err=\(stageError)")
            return
        }
        let built = result.entries
        entries = built
        lastFailed = 0
        saveEntries()
        refreshDerivedState()
        state.completed = built.count
        state.total = built.count
        state.message = built.isEmpty
            ? "没有可生成的 STRM 条目；请先完成扫描、刮削与同步，或开启未刮削条目选项"
            : "STRM 映射单已生成：\(built.count) 条（已回写 \(state.writtenBack) · 待上传 \(state.pendingUpload)）"
        PeachLog("STRM 生成完成 count=\(built.count) pending=\(state.pendingUpload) dir=\(stagingDirectory.path)")
    }

    private func performUpload() async {
        state.operation = "上传"
        guard !entries.isEmpty else {
            lastFailed = 0
            state.failed = 0
            state.message = "尚无 STRM 映射单，请先点「生成」"
            return
        }
        guard let account = Peach115AccountStore.shared.activeAccount ?? Peach115AccountStore.shared.accounts.first,
              !Peach115AccountStore.shared.cookie(for: account.id).isEmpty else {
            lastFailed = 0
            state.failed = 0
            state.message = "尚未登录 115，无法上传 STRM 索引"
            return
        }
        let client = PeachSTRMRealClientAdapter()
        let uploadSettings = PeachSettingsStore.shared.snapshot()
        let channels = Peach115UploadPolicy.effectiveChannels(
            configured: uploadSettings.maxUploadConcurrent,
            memoryCap: PeachMemoryGovernor.shared.snapshot.uploadConcurrency
        )
        let pacer = PeachSTRMUploadPacer(
            initLanes: Peach115UploadPolicy.initLaneCount(channels: channels),
            commitLanes: channels
        )
        let staging = stagingDirectory
        let accountID = account.id
        state.message = "正在查找/创建 115 /MOM_STRM 目录…"
        let remoteDirectory: String
        do {
            let settings = PeachSettingsStore.shared.snapshot()
            let cached = settings.strmRemoteAccountID == accountID ? settings.strmRemoteDirectoryID : ""
            remoteDirectory = try await PeachSTRMIndexTransport.ensureRemoteDirectory(client: client, accountID: accountID, cachedID: cached)
            if remoteDirectory != settings.strmRemoteDirectoryID || settings.strmRemoteAccountID != accountID {
                PeachSettingsStore.shared.update {
                    $0.strmRemoteDirectoryID = remoteDirectory
                    $0.strmRemoteAccountID = accountID
                }
            }
            state.remoteDirectoryID = remoteDirectory
        } catch {
            let rate = PeachSTRMIndexError.isRateLimit(error)
            lastFailed = 0
            state.failed = 0
            state.message = rate ? "115 接口 405/429，已暂停；请 120 秒后再试" : "定位 /MOM_STRM 目录失败：\(error.localizedDescription)"
            return
        }

        state.message = "正在列举 /MOM_STRM 现有文件…"
        let remoteFiles: [Peach115Entry]
        do {
            remoteFiles = try await PeachSTRMIndexTransport.listAllEntries(client: client, directoryID: remoteDirectory, accountID: accountID, filesOnly: true)
        } catch {
            let rate = PeachSTRMIndexError.isRateLimit(error)
            lastFailed = 0
            state.failed = 0
            state.message = rate ? "115 列目录 405/429，已暂停；请 120 秒后再试" : "列举 /MOM_STRM 失败：\(error.localizedDescription)"
            return
        }

        let snapshot = entries
        let targetDirectory = remoteDirectory
        state.total = snapshot.count
        state.completed = 0
        let outcome = await PeachSTRMIndexTransport.upload(
            entries: snapshot,
            stagingDirectory: staging,
            accountID: accountID,
            directoryID: targetDirectory,
            remoteFiles: remoteFiles,
            client: client,
            pacer: pacer,
            maxConcurrency: channels,
            progress: { [weak self] done, total, note in
                Task { @MainActor in
                    guard let self else { return }
                    if total > 0 {
                        self.state.total = total
                        self.state.completed = min(total, max(0, done))
                    }
                    self.state.message = "\(note) · \(self.state.operation)"
                }
            }
        )
        if Task.isCancelled { return }

        let now = Date()
        let uploadedSet = Set(outcome.uploaded.map { $0.lowercased() })
        let skippedSet = Set(outcome.skipped.map { $0.lowercased() })
        var updated = entries
        for index in updated.indices {
            let name = updated[index].fileName.lowercased()
            if uploadedSet.contains(name) || skippedSet.contains(name) {
                updated[index].uploadedDigest = updated[index].contentDigest
                updated[index].uploadedAt = now
            }
        }
        entries = updated
        saveEntries()
        lastFailed = outcome.failed.count
        refreshDerivedState(preserveMessage: true)
        state.completed = outcome.uploaded.count + outcome.skipped.count
        state.total = snapshot.count
        if outcome.rateLimited {
            state.message = outcome.message.isEmpty ? "115 上传接口 405/429，已暂停并保留剩余待上传" : outcome.message
        } else if outcome.failed.isEmpty {
            state.message = "STRM 上传完成：上传 \(outcome.uploaded.count) · 跳过相同 \(outcome.skipped.count)" + (outcome.deletedCount > 0 ? " · 替换旧文件 \(outcome.deletedCount)" : "")
        } else {
            state.message = "STRM 上传部分失败：\(outcome.message)"
        }
        PeachLog("STRM 上传结束 uploaded=\(outcome.uploaded.count) skipped=\(outcome.skipped.count) failed=\(outcome.failed.count) deleted=\(outcome.deletedCount) rateLimited=\(outcome.rateLimited)")
    }
}
