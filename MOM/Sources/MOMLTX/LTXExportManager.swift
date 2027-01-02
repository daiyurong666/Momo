import Foundation
import Combine
import MOMDesign
import MOMPeach

public enum LTXExportStartError: LocalizedError, Sendable {
    case alreadyRunning
    case gateRequired
    case emptyCatalog

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            return "已有导出任务正在进行，请前往「下载与磁力 → 下载中心」查看进度"
        case .gateRequired:
            return "请先点击右上角「更多 → 过门」完成验证，再导出全站链接"
        case .emptyCatalog:
            return "LTX 目录为空，暂无可导出资源"
        }
    }
}

/// 导出批次队列：所有 worker 原子领取 50 条一批的查询任务。
private actor LTXExportBatchQueue {
    private let batches: [[String]]
    private var index = 0

    init(batches: [[String]]) {
        self.batches = batches
    }

    func next() -> [String]? {
        guard index < batches.count else { return nil }
        let batch = batches[index]
        index += 1
        return batch
    }
}

/// 全站导出全局节流器：
/// 24 个 worker 共享同一个请求节奏与冷却窗口，避免独立会话同时打满服务端限流阈值；
/// 一旦任意 worker 收到 429 / 1015，所有 worker 立即同步冷却，并按 retry_after 等待后重试。
private actor LTXExportRateLimiter {
    static let shared = LTXExportRateLimiter(initialInterval: 0.8)

    private let initialInterval: TimeInterval
    private var minInterval: TimeInterval
    private var cooldownUntil: Date = .distantPast
    private var nextSlot: Date = .distantPast

    init(initialInterval: TimeInterval) {
        self.initialInterval = initialInterval
        self.minInterval = initialInterval
    }

    func acquire() async {
        while !Task.isCancelled {
            let now = Date()
            let cooldownRemaining = cooldownUntil.timeIntervalSince(now)
            if cooldownRemaining > 0 {
                let wait = min(cooldownRemaining, 70)
                try? await Task.sleep(nanoseconds: UInt64(max(0.05, wait) * 1_000_000_000))
                continue
            }
            let slot = max(now, nextSlot)
            nextSlot = slot.addingTimeInterval(minInterval)
            let delay = slot.timeIntervalSince(now)
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            if cooldownUntil > Date() { continue }
            return
        }
    }

    func noteRateLimit(retryAfter: TimeInterval?) {
        let seconds = max(2, min(retryAfter ?? 60, 90))
        let until = Date().addingTimeInterval(seconds)
        if until > cooldownUntil { cooldownUntil = until }
        minInterval = min(2.0, max(initialInterval, minInterval * 1.5))
        nextSlot = max(nextSlot, cooldownUntil)
    }
}

private struct LTXExportWorkerResult: Sendable {
    let fetched: [LTXItem]
    let failedItems: Int
}

/// LTX 全站磁力 / ed2k 后台导出：
/// - 一次批量查询 50 条（服务端上游接口上限），24 个独立加密会话并发领取批次，
///   但所有真实请求通过全局节流器错峰发出，避免并发瞬时触发 429；
/// - 后台静默写文件，实时进度写入 PeachExportCenter（下载中心）；
/// - 每批遇到 429 / Cloudflare 1015 时读取 retry_after 全局冷却并重试，403 立即停止该批避免无效重试；
/// - 完成后写 UTF-8 TXT，按女优 → 番号 → 链接分组，并在下载中心右滑分享 / 删除。
@MainActor
public final class LTXExportManager: ObservableObject {
    public static let shared = LTXExportManager()
    public static let maxConcurrentWorkers = 24
    public static let batchSize = 50

    @Published public private(set) var isRunning = false
    private var runningTask: Task<Void, Never>?

    private init() {}

    @discardableResult
    public func startExport() throws -> UUID {
        guard !isRunning else { throw LTXExportStartError.alreadyRunning }
        let store = LTXCatalogStore.shared
        // 导出起点是同步入口；如果页面尚未完成后台加载，这里同步兜底一次，保证导出拿到完整目录。
        store.loadFromDisk()
        let snapshot = store.items
        guard !snapshot.isEmpty else { throw LTXExportStartError.emptyCatalog }

        let credentials: LTXGateCredentials
        do {
            credentials = try LTXService.shared.exportCredentials()
        } catch {
            throw LTXExportStartError.gateRequired
        }

        let fileName = LTXExportFormatter.fileName()
        let taskID = PeachExportCenter.shared.createTask(
            title: "LTX 全站磁力 / ed2k 导出",
            fileName: fileName,
            total: snapshot.count
        )

        var batches: [[String]] = []
        batches.reserveCapacity((snapshot.count + Self.batchSize - 1) / Self.batchSize)
        var cursor = 0
        while cursor < snapshot.count {
            let end = min(cursor + Self.batchSize, snapshot.count)
            batches.append(snapshot[cursor..<end].map(\.code))
            cursor = end
        }

        isRunning = true
        runningTask = Task { [weak self] in
            await self?.runExport(
                taskID: taskID,
                items: snapshot,
                batches: batches,
                credentials: credentials,
                fileName: fileName
            )
        }
        return taskID
    }

    private func runExport(
        taskID: UUID,
        items: [LTXItem],
        batches: [[String]],
        credentials: LTXGateCredentials,
        fileName: String
    ) async {
        defer {
            isRunning = false
            runningTask = nil
        }

        let queue = LTXExportBatchQueue(batches: batches)
        let limiter = LTXExportRateLimiter.shared
        let workerCount = max(1, min(Self.maxConcurrentWorkers, batches.count))
        MOMRuntimeLog.log("[LTX导出] 开始 task=\(taskID.uuidString) items=\(items.count) batches=\(batches.count) workers=\(workerCount) batchSize=\(Self.batchSize) 全局串行节流=0.8s")

        let results = await withTaskGroup(of: LTXExportWorkerResult.self, returning: [LTXExportWorkerResult].self) { group in
            for _ in 0..<workerCount {
                group.addTask {
                    let client = LTXClient(cookieHeader: credentials.cookieHeader, userAgent: credentials.userAgent)
                    var fetched: [LTXItem] = []
                    var failedItems = 0

                    while let batch = await queue.next() {
                        if Task.isCancelled { break }
                        var batchItems: [LTXItem] = []
                        var lastError: Error?
                        var rateLimitRetries = 0
                        var transportRetries = 0

                        while !Task.isCancelled {
                            await limiter.acquire()
                            do {
                                batchItems = try await client.fetchItems(codes: batch)
                                lastError = nil
                                break
                            } catch {
                                lastError = error
                                if Self.isGateExpired(error) || Task.isCancelled { break }
                                if Self.isRateLimited(error) {
                                    if rateLimitRetries >= 6 { break }
                                    rateLimitRetries += 1
                                    let retryAfter = Self.retryAfterSeconds(from: error)
                                    await limiter.noteRateLimit(retryAfter: retryAfter)
                                    let waitLabel = retryAfter.map { "\(Int($0))s" } ?? "自适应冷却"
                                    MOMRuntimeLog.log("[LTX导出] 触发限流，全局冷却 \(waitLabel) codes=\(batch.first ?? "").. size=\(batch.count)")
                                    continue
                                }
                                if transportRetries >= 3 { break }
                                transportRetries += 1
                                let seconds = 0.6 * pow(2.0, Double(transportRetries - 1))
                                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                            }
                        }

                        let batchFailed = batchItems.isEmpty
                        let missingItems = max(0, batch.count - batchItems.count)
                        if batchFailed {
                            failedItems += batch.count
                            if let lastError {
                                MOMRuntimeLog.log("[LTX导出] 批次失败 codes=\(batch.first ?? "").. size=\(batch.count) error=\(lastError.localizedDescription)")
                            }
                        } else {
                            if missingItems > 0 {
                                failedItems += missingItems
                                MOMRuntimeLog.log("[LTX导出] 批次部分返回 codes=\(batch.first ?? "").. size=\(batch.count) returned=\(batchItems.count) missing=\(missingItems)")
                            }
                            fetched.append(contentsOf: batchItems)
                        }

                        let linksInBatch = Set(
                            batchItems.flatMap { item in
                                item.allResources.filter(\.isPlayable).map { $0.link.trimmingCharacters(in: .whitespacesAndNewlines) }
                            }
                        ).count
                        let failedDelta = batchFailed ? batch.count : missingItems
                        await MainActor.run {
                            PeachExportCenter.shared.advance(
                                id: taskID,
                                processed: batch.count,
                                linkDelta: linksInBatch,
                                failedDelta: failedDelta
                            )
                        }
                    }

                    return LTXExportWorkerResult(fetched: fetched, failedItems: failedItems)
                }
            }

            var collected: [LTXExportWorkerResult] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }

        if Task.isCancelled {
            PeachExportCenter.shared.fail(id: taskID, message: "导出已取消")
            return
        }

        let fetchedItems = results.flatMap(\.fetched)
        let failedItems = results.reduce(0) { $0 + $1.failedItems }
        var fetchedByCode: [String: LTXItem] = [:]
        fetchedByCode.reserveCapacity(fetchedItems.count)
        for item in fetchedItems where !item.code.isEmpty {
            fetchedByCode[item.code.uppercased()] = item
        }

        var resourceUpdates: [String: [LTXResource]] = [:]
        resourceUpdates.reserveCapacity(fetchedByCode.count)
        for (code, fetched) in fetchedByCode where !fetched.allResources.isEmpty {
            resourceUpdates[code] = fetched.allResources
        }
        if !resourceUpdates.isEmpty {
            LTXCatalogStore.shared.updateResourcesBatch(resourceUpdates)
        }

        var enriched: [LTXItem] = []
        enriched.reserveCapacity(items.count)
        for var item in items {
            if let fetched = fetchedByCode[item.code.uppercased()], !fetched.allResources.isEmpty {
                item.mergeResources(fetched.allResources)
            }
            enriched.append(item)
        }

        let content = LTXExportFormatter.build(items: enriched)
        guard content.uniqueLinkCount > 0 else {
            let reason: String
            if failedItems > 0 {
                reason = "未获取到任何磁力 / ed2k 链接（失败 \(failedItems) 条），请确认过门凭证仍有效后重试"
            } else {
                reason = "当前目录中没有可导出的磁力 / ed2k 链接"
            }
            PeachExportCenter.shared.fail(id: taskID, message: reason)
            MOMRuntimeLog.log("[LTX导出] 失败 task=\(taskID.uuidString) fetched=\(fetchedItems.count) failedItems=\(failedItems) reason=\(reason)")
            return
        }

        let outputURL = PeachExportCenter.shared.outputURL(fileName: fileName)
        do {
            try content.text.write(to: outputURL, atomically: true, encoding: .utf8)
        } catch {
            let message = "写入导出文件失败：\(error.localizedDescription)"
            PeachExportCenter.shared.fail(id: taskID, message: message)
            MOMRuntimeLog.log("[LTX导出] 写文件失败 task=\(taskID.uuidString) error=\(error.localizedDescription)")
            return
        }

        let failedSuffix = failedItems > 0 ? " · 失败批次条目 \(failedItems)" : ""
        let summary = "含链接 \(content.linkedItemCount) / \(content.itemCount) 条 · \(content.uniqueLinkCount) 条唯一链接 · \(content.actressCount) 位女优\(failedSuffix)"
        PeachExportCenter.shared.complete(
            id: taskID,
            outputURL: outputURL,
            summary: summary,
            linkCount: content.uniqueLinkCount
        )
        let bytes = (try? Data(contentsOf: outputURL).count) ?? 0
        MOMRuntimeLog.log("[LTX导出] 完成 task=\(taskID.uuidString) items=\(content.itemCount) linked=\(content.linkedItemCount) links=\(content.uniqueLinkCount) actresses=\(content.actressCount) failed=\(failedItems) bytes=\(bytes)")
    }

    private nonisolated static func isGateExpired(_ error: Error) -> Bool {
        guard let ltx = error as? LTXError else { return false }
        if case .server(let status, _) = ltx {
            return status == 401 || status == 403
        }
        return false
    }

    private nonisolated static func isRateLimited(_ error: Error) -> Bool {
        guard let ltx = error as? LTXError else { return false }
        guard case .server(let status, let message) = ltx else { return false }
        if status == 429 || status == 503 { return true }
        let lower = message.lowercased()
        return message.contains("请求过于频繁") || lower.contains("too many requests") || lower.contains("1015")
    }

    private nonisolated static func retryAfterSeconds(from error: Error) -> TimeInterval? {
        guard let ltx = error as? LTXError else { return nil }
        guard case .server(_, let message) = ltx else { return nil }
        if let regex = try? NSRegularExpression(pattern: "\"retry_after\"\\s*:\\s*(\\d+(?:\\.\\d+)?)", options: []),
           let match = regex.firstMatch(in: message, options: [], range: NSRange(location: 0, length: (message as NSString).length)),
           match.numberOfRanges > 1,
           let seconds = Double((message as NSString).substring(with: match.range(at: 1))), seconds > 0 {
            return seconds
        }
        if message.contains("一分钟") { return 60 }
        if message.contains("1015") { return 60 }
        return nil
    }
}