import Foundation
import Combine

/// 媒体库持久化：扫描/刮削/入库结果统一落盘，供作品库、抽奖、女优与详情使用。
/// 所有写入在 MainActor 串行执行；单条更新合并 0.5s 落盘，扫描批量入库只发布一次 items，
/// 编码与磁盘写入放到串行后台队列，避免 3000 条入库时主线程 O(n²) 复制与 JSON 写盘阻塞。
@MainActor
public final class PeachLibraryStore: ObservableObject {
    public static let shared = PeachLibraryStore()

    @Published public private(set) var items: [PeachLibraryItem] = []

    private let fileURL = PeachPaths.databaseFile("peach-library.json")
    private let saveQueue = DispatchQueue(label: "com.hzs.mom.mompeach.library-save", qos: .utility)
    private var saveTask: Task<Void, Never>?
    private var saveGeneration: UInt64 = 0

    private init() {
        if let saved = PeachJSON.load([PeachLibraryItem].self, from: fileURL) {
            items = saved
        }
    }

    private func saveSnapshot(_ snapshot: [PeachLibraryItem], to url: URL) {
        saveQueue.async {
            PeachJSON.save(snapshot, to: url)
        }
    }

    private func saveAsync() {
        saveGeneration &+= 1
        let snapshot = items
        saveSnapshot(snapshot, to: fileURL)
    }

    public func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.saveTask = nil
            self.saveAsync()
        }
    }

    /// 立即把待写内容落盘（流水线结束/取消/切后台时调用）。
    /// 同一串行队列按顺序写完旧快照再写最新快照，既保证退出前落盘，也不会被早先排队的旧快照覆盖。
    public func flushSave() {
        saveTask?.cancel()
        saveTask = nil
        saveGeneration &+= 1
        let snapshot = items
        let url = fileURL
        saveQueue.sync {
            PeachJSON.save(snapshot, to: url)
        }
    }

    /// 立即排队落盘但不阻塞调用线程：MainActor 上的取消/收尾路径专用。
    /// 与 flushSave 共用同一条串行队列，旧快照写完后再写最新快照，保证最终状态最新且不卡主线程。
    public func flushSaveAsync() {
        saveTask?.cancel()
        saveTask = nil
        saveGeneration &+= 1
        let snapshot = items
        saveSnapshot(snapshot, to: fileURL)
    }

    public var scrapedItems: [PeachLibraryItem] { items.filter { $0.status == .scraped } }
    /// 真正完成入库读取的「已入库」口径：扫描阶段预标已入库但尚待读取 115 产物的条目不计数，
    /// 避免重新扫描合并时“已入库”统计被待读/候选条目带高。
    public var importedItems: [PeachLibraryItem] { items.filter { $0.status == .scraped && !$0.needsMetadataHydration } }
    public var unscrapedItems: [PeachLibraryItem] { items.filter { $0.status == .unscraped || $0.status == .failed } }
    /// 扫描阶段判定 115 产物齐全、已直接计入入库，但元数据还没从远端 NFO 水化的条目。
    public var hydrationItems: [PeachLibraryItem] { items.filter { $0.status == .scraped && $0.needsMetadataHydration } }
    public var failedItems: [PeachLibraryItem] { items.filter { $0.status == .failed } }
    /// 5.1 馆藏作品口径：只有详情页点过「喜欢」的条目才进入馆藏，和是否已刮削无关。
    public var favoriteItems: [PeachLibraryItem] { items.filter { $0.isFavorite } }

    public func item(for recordID: String) -> PeachLibraryItem? {
        items.first { $0.record.id == recordID }
    }

    public func upsert(record: PeachMediaRecord, metadata: PeachMediaMetadata = PeachMediaMetadata(), status: PeachMediaStatus, lastError: String = "", localPosterPath: String = "", localNfoPath: String = "") {
        var updated = items
        if let index = updated.firstIndex(where: { $0.record.id == record.id }) {
            var existing = updated[index]
            existing.record = record
            if !metadata.title.isEmpty || existing.metadata.title.isEmpty { existing.metadata = metadata }
            existing.status = status
            existing.lastError = lastError
            existing.updatedAt = Date()
            if !localPosterPath.isEmpty { existing.localPosterPath = localPosterPath }
            if !localNfoPath.isEmpty { existing.localNfoPath = localNfoPath }
            updated[index] = existing
        } else {
            updated.append(PeachLibraryItem(record: record, metadata: metadata, status: status, lastError: lastError, updatedAt: Date(), localPosterPath: localPosterPath, localNfoPath: localNfoPath))
        }
        items = updated
        scheduleSave()
    }

    /// 批量入库：一次索引、一次 items 发布、一次后台编码写盘。
    /// 绝不能边循环边 items.append——@Published 数组每次 append 都会复制整库并广播 objectWillChange，
    /// 3000 条批量会让主线程出现 O(n²) 拷贝与 3000 次 SwiftUI 重排。
    public func upsertBatch(records: [PeachMediaRecord], status: PeachMediaStatus, preserveScraped: Bool = false, immediateSave: Bool = true) {
        guard !records.isEmpty else { return }
        var updated = items
        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(updated.count + records.count)
        for (index, item) in updated.enumerated() { indexByID[item.record.id] = index }
        let now = Date()
        var changed = 0
        for record in records {
            if let index = indexByID[record.id] {
                var existing = updated[index]
                if preserveScraped && existing.status == .scraped { continue }
                existing.record = record
                existing.status = status
                existing.updatedAt = now
                if status == .scraped { existing.lastError = "" }
                updated[index] = existing
                changed += 1
            } else {
                indexByID[record.id] = updated.count
                updated.append(PeachLibraryItem(record: record, metadata: PeachMediaMetadata(), status: status, lastError: "", updatedAt: now))
                changed += 1
            }
        }
        if changed > 0 {
            items = updated
            if immediateSave { flushSave() } else { scheduleSave() }
        }
        PeachLog("媒体库批量入库 \(records.count) 条（变更 \(changed)）status=\(status.rawValue) total=\(items.count)")
    }

    /// 扫描/入库收敛：按每条记录的产物齐全判定分批写入状态。
    /// 5.1 口径：115 远端已有 NFO/封面/剧照且满足刮削配置要求的资源，扫描阶段就是「已入库」，
    /// 直接计入入库数量，不再进入未刮削；只需后台把远端元数据水化到本地，不重复在线刮削。
    @discardableResult
    public func upsertScanResults(records: [PeachMediaRecord], immediateSave: Bool = true) -> (imported: Int, ready: Int, pending: Int) {
        guard !records.isEmpty else { return (0, 0, 0) }
        var updated = items
        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(updated.count + records.count)
        for (index, item) in updated.enumerated() { indexByID[item.record.id] = index }
        let now = Date()
        var imported = 0
        var ready = 0
        var pending = 0
        var changed = 0
        for record in records {
            let complete = record.scanArtifactsComplete
            if let index = indexByID[record.id] {
                var existing = updated[index]
                existing.record = record
                existing.updatedAt = now
                if existing.status == .scraped {
                    // 已入库条目不被扫描降级；只补齐新记录字段与产物状态。
                    if complete, existing.metadata.title.isEmpty, existing.status == .scraped {
                        existing.needsMetadataHydration = existing.needsMetadataHydration || existing.metadata.title.isEmpty
                    }
                    imported += 1
                    if complete { ready += 1 }
                } else if complete {
                    existing.status = .scraped
                    existing.lastError = ""
                    existing.needsMetadataHydration = existing.metadata.title.isEmpty
                    imported += 1
                    ready += 1
                    changed += 1
                } else {
                    existing.status = .unscraped
                    existing.needsMetadataHydration = false
                    pending += 1
                    changed += 1
                }
                updated[index] = existing
            } else {
                if complete {
                    updated.append(PeachLibraryItem(
                        record: record,
                        metadata: PeachMediaMetadata(),
                        status: .scraped,
                        lastError: "",
                        updatedAt: now,
                        needsMetadataHydration: true
                    ))
                    imported += 1
                    ready += 1
                } else {
                    updated.append(PeachLibraryItem(
                        record: record,
                        metadata: PeachMediaMetadata(),
                        status: .unscraped,
                        lastError: "",
                        updatedAt: now
                    ))
                    pending += 1
                }
                indexByID[record.id] = updated.count
                changed += 1
            }
        }
        if changed > 0 {
            items = updated
            if immediateSave { flushSave() } else { scheduleSave() }
        } else if immediateSave {
            flushSave()
        }
        PeachLog("扫描入库收敛 \(records.count) 条：本轮产物齐全 \(ready) 条 · 待刮削 \(pending) 条 · 库内已入库 \(importedItems.count) 条 · 待读 \(hydrationItems.count) 条 · 媒体库总数 \(items.count)")
        return (imported, ready, pending)
    }

    /// 仅用于「放弃/丢弃扫描会话」或用户主动清空时移除云盘未刮削条目。
    /// 正常扫描、续扫、增量对账、重建快照都不得调用：扫描结果必须跨轮次持久化合并，
    /// 上一轮未刮削记录绝不能在重新点扫描后消失。
    @discardableResult
    public func pruneCloudUnscraped(keepingIDs: Set<String>) -> Int {
        let removedIDs = items.filter { item in
            item.record.source == .cloud115
                && (item.status == .unscraped || item.status == .failed)
                && !keepingIDs.contains(item.record.id)
        }.map(\.record.id)
        guard !removedIDs.isEmpty else { return 0 }
        let removedSet = Set(removedIDs)
        items.removeAll { removedSet.contains($0.record.id) }
        scheduleSave()
        PeachLog("媒体库扫描对账：清理旧云盘未刮削/失败记录 \(removedIDs.count) 条，当前未刮削 \(unscrapedItems.count) 条 · 已入库 \(importedItems.count) 条 · 待读 \(hydrationItems.count) 条")
        return removedIDs.count
    }

    /// 恢复扫描断点、增量快照或续扫时调用：只把本轮记录 upsert 合并进媒体库，
    /// 绝不清理上一轮未刮削/失败/已入库记录。上一轮已扫描结果全部保留，本轮的未刮削条目继续累积/更新。
    @discardableResult
    public func reconcileCloudScan(records: [PeachMediaRecord]) -> (pruned: Int, imported: Int, ready: Int, pending: Int) {
        let before = items.count
        let result = upsertScanResults(records: records, immediateSave: false)
        if !records.isEmpty { scheduleSave() }
        PeachLog("扫描结果合并：本轮 \(records.count) 条 · 保留旧记录 \(before) 条 · 合并后 \(items.count) 条（未刮削 \(unscrapedItems.count) · 待读产物 \(hydrationItems.count) · 已入库 \(importedItems.count)）")
        return (0, result.imported, result.ready, result.pending)
    }

    /// 远端 NFO/封面/剧照已水化完成：清掉待水化标记，条目继续留在已入库。
    public func markHydrated(recordID: String) {
        guard let index = items.firstIndex(where: { $0.record.id == recordID }) else { return }
        guard items[index].needsMetadataHydration else { return }
        var updated = items
        updated[index].needsMetadataHydration = false
        updated[index].updatedAt = Date()
        items = updated
        scheduleSave()
    }

    /// 入库读取 115 产物成功：一次写入记录、在线 NFO 解析出的元数据（封面/剧照为 mom115:// 在线地址），
    /// 清掉待读取标记；不落地任何封面/剧照/nfo 文件。
    public func applyHydrated(record: PeachMediaRecord, metadata: PeachMediaMetadata) {
        var updated = items
        guard let index = updated.firstIndex(where: { $0.record.id == record.id }) else { return }
        var existing = updated[index]
        existing.record = record
        if !metadata.title.isEmpty || existing.metadata.title.isEmpty {
            existing.metadata = metadata
        }
        existing.status = .scraped
        existing.lastError = ""
        existing.needsMetadataHydration = false
        existing.updatedAt = Date()
        updated[index] = existing
        items = updated
        scheduleSave()
    }

    /// 入库读取 115 产物失败：保持已入库状态，把条目留在待读取队列（needsMetadataHydration 不清），
    /// 再次点「入库」只重试剩余的待读取条目，不重扫、不进入在线刮削。
    public func recordImportHydrationFailure(recordID: String, message: String) {
        guard let index = items.firstIndex(where: { $0.record.id == recordID }) else { return }
        var updated = items
        updated[index].lastError = message
        updated[index].needsMetadataHydration = true
        updated[index].updatedAt = Date()
        items = updated
        scheduleSave()
    }

    /// 旧水化失败路径（在线刮削写产物后）：保留已入库状态，只记录最后一次错误信息。
    public func markHydrationFailure(recordID: String, message: String) {
        guard let index = items.firstIndex(where: { $0.record.id == recordID }) else { return }
        var updated = items
        updated[index].lastError = message
        updated[index].updatedAt = Date()
        // 失败不再无限重试：清掉水化标记，下一次「刮削」只处理真正未入库的条目。
        updated[index].needsMetadataHydration = false
        items = updated
        scheduleSave()
    }

    /// 115 产物同步完成后的同步结果回写：保留原条目 ID，只把最终目录、视频名和产物状态写回，
    /// 避免为了拿同步后的目录再次全量扫描导致重复条目或重复请求。
    @discardableResult
    public func applySyncWriteback(recordID: String, targetFolderID: String, code: String) -> Bool {
        guard !recordID.isEmpty, !targetFolderID.isEmpty else { return false }
        var updated = items
        guard let index = updated.firstIndex(where: { $0.record.id == recordID }) else { return false }
        var record = updated[index].record
        let safeCode = PeachSTRMMapping.safeCode(code)
        if !safeCode.isEmpty {
            let ext = (record.name as NSString).pathExtension
            record.name = ext.isEmpty ? safeCode : "\(safeCode).\(ext)"
            let parent = (record.path as NSString).deletingLastPathComponent
            record.path = parent.isEmpty ? record.name : "\(parent)/\(record.name)"
        }
        record.directoryIdentifier = targetFolderID
        if record.isSTRMIndexOnly {
            record.strmOriginalDirectoryID = targetFolderID
        }
        record.scanArtifactsComplete = true
        updated[index].record = record
        updated[index].status = .scraped
        updated[index].needsMetadataHydration = false
        updated[index].updatedAt = Date()
        items = updated
        flushSave()
        PeachLog("媒体库同步结果回写 record=\(recordID.prefix(8)) code=\(safeCode) 目录已更新，保留原条目 ID")
        return true
    }

    public func update(item: PeachLibraryItem) {
        var updated = items
        guard let index = updated.firstIndex(where: { $0.id == item.id }) else {
            updated.append(item)
            items = updated
            scheduleSave()
            return
        }
        updated[index] = item
        items = updated
        scheduleSave()
    }

    public func remove(recordID: String) {
        let removedCover = items.first(where: { $0.record.id == recordID })?.coverPath ?? ""
        if !removedCover.isEmpty { try? FileManager.default.removeItem(atPath: removedCover) }
        var updated = items
        updated.removeAll { $0.record.id == recordID }
        items = updated
        scheduleSave()
    }

    public func replaceAll(_ newItems: [PeachLibraryItem]) {
        items = newItems
        flushSave()
    }

    // MARK: - 5.1 喜欢（馆藏作品）与封面手动裁切覆盖

    @discardableResult
    public func setFavorite(_ favorite: Bool, recordID: String) -> Bool {
        var updated = items
        guard let index = updated.firstIndex(where: { $0.record.id == recordID }) else { return false }
        guard updated[index].isFavorite != favorite else { return true }
        updated[index].isFavorite = favorite
        updated[index].updatedAt = Date()
        items = updated
        scheduleSave()
        PeachLog("馆藏喜欢变更 record=\(recordID) favorite=\(favorite) 馆藏总数=\(updated.filter { $0.isFavorite }.count)")
        return true
    }

    @discardableResult
    public func toggleFavorite(recordID: String) -> Bool {
        let current = item(for: recordID)?.isFavorite ?? false
        let next = !current
        _ = setFavorite(next, recordID: recordID)
        return next
    }

    /// 写入手动裁切封面并绑定到媒体库条目；原刮削封面地址保留在 originalPosterURLString 供恢复。
    @discardableResult
    public func setCoverPath(_ coverPath: String, recordID: String, originalPosterURL: String? = nil) -> Bool {
        var updated = items
        guard let index = updated.firstIndex(where: { $0.record.id == recordID }) else { return false }
        if updated[index].originalPosterURLString.isEmpty {
            let original = originalPosterURL ?? updated[index].metadata.posterURLString
            updated[index].originalPosterURLString = original
        }
        updated[index].coverPath = coverPath
        updated[index].updatedAt = Date()
        items = updated
        scheduleSave()
        PeachLog("封面手动裁切已绑定媒体库 record=\(recordID) path=\(coverPath)")
        return true
    }

    /// 恢复原封面：删除 Covers/<identifier>.jpg 并清空覆盖层，刮削原始封面地址继续生效。
    @discardableResult
    public func restoreOriginalCover(recordID: String) -> Bool {
        var updated = items
        guard let index = updated.firstIndex(where: { $0.record.id == recordID }) else { return false }
        let old = updated[index].coverPath
        if !old.isEmpty { try? FileManager.default.removeItem(atPath: old) }
        updated[index].coverPath = ""
        updated[index].updatedAt = Date()
        items = updated
        scheduleSave()
        PeachLog("恢复原封面 record=\(recordID)")
        return true
    }

    @discardableResult
    public func setAutoCropEnabled(_ enabled: Bool, recordID: String) -> Bool {
        var updated = items
        guard let index = updated.firstIndex(where: { $0.record.id == recordID }) else { return false }
        guard updated[index].autoCropEnabled != enabled else { return true }
        updated[index].autoCropEnabled = enabled
        updated[index].updatedAt = Date()
        items = updated
        scheduleSave()
        return true
    }

    public func search(_ keyword: String) -> [PeachLibraryItem] {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter {
            $0.metadata.title.lowercased().contains(q) ||
            $0.metadata.normalizedNumber.lowercased().contains(q) ||
            $0.record.name.lowercased().contains(q) ||
            $0.metadata.actorNames.contains(where: { $0.lowercased().contains(q) })
        }
    }
}
