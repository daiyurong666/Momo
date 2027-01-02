import Foundation
import UIKit

/// 115 在线产物图片加载器：只做内存缓存 + 并发去重 + 批量取链 + 并发下载，不写任何磁盘缓存。
/// 供 PeachPosterImage / PeachFillImage / 详情剧照 / 封面裁切共用；行为与 JAV 在线封面/剧照一致。
/// 列表/详情同时涌入多张 mom115 图片时，50ms 聚合并按 30 张/批合并成 1 次 downurl，避免逐张图片各占一次
/// 0.7/s 的 downurl 限速槽；取链成功后 24 路并发下载图片到内存。
public final class Peach115OnlineArtifactLoader: @unchecked Sendable {
    public static let shared = Peach115OnlineArtifactLoader()

    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inflight: [String: Inflight] = [:]
    private let gate = Gate(limit: Peach115DownurlBatchPlanner.onlineImageDownloadConcurrency)
    private let sourceBatcher = SourceBatchResolver(gatherNanoseconds: 50_000_000)

    private struct Inflight {
        let id: UUID
        let task: Task<UIImage?, Never>
    }

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private actor Gate {
        private let limit: Int
        private var active = 0
        private var waiters: [Waiter] = []

        init(limit: Int) { self.limit = limit }

        func acquire() async -> Bool {
            if Task.isCancelled { return false }
            if active < limit {
                active += 1
                return true
            }
            let waiterID = UUID()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled {
                        continuation.resume(returning: false)
                    } else {
                        waiters.append(Waiter(id: waiterID, continuation: continuation))
                    }
                }
            } onCancel: {
                Task { await self.cancelWaiter(waiterID) }
            }
        }

        private func cancelWaiter(_ id: UUID) {
            guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(returning: false)
        }

        func release() {
            if waiters.isEmpty {
                active = max(0, active - 1)
            } else {
                let next = waiters.removeFirst()
                next.continuation.resume(returning: true)
            }
        }
    }

    /// 把几乎同时到达的 mom115 图片取链请求聚合为批量 downurl：
    /// - 50ms 窗口内最多 30 个不同文件合并为 1 次 resolvePlaybackSources(pickCodes:fileIDs:)；
    /// - 批量响应按 fileID（空则 pickCode）回填到各等待者；
    /// - 批量失败不递归拆分、不逐条补发 downurl，等待者统一拿 nil 交给外层有限重试，避免触发 115 风控；
    /// - 等待者取消时从待发批次移除并立即返回 nil，不阻塞其它图片。
    private actor SourceBatchResolver {
        private struct PendingRequest {
            let pickCode: String
            let fileID: String
            let accountID: String
            var waiters: [UUID: CheckedContinuation<[Peach115PlaybackSource]?, Never>]
        }

        private let gatherNanoseconds: UInt64
        private var pending: [String: PendingRequest] = [:]
        private var flushScheduled = false

        init(gatherNanoseconds: UInt64) {
            self.gatherNanoseconds = gatherNanoseconds
        }

        func resolve(pickCode: String, fileID: String, accountID: String) async -> [Peach115PlaybackSource]? {
            if Task.isCancelled { return nil }
            let key = "\(accountID)|\(pickCode)|\(fileID)"
            let waiterID = UUID()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<[Peach115PlaybackSource]?, Never>) in
                    if Task.isCancelled {
                        continuation.resume(returning: nil)
                        return
                    }
                    if var item = pending[key] {
                        item.waiters[waiterID] = continuation
                        pending[key] = item
                    } else {
                        pending[key] = PendingRequest(
                            pickCode: pickCode,
                            fileID: fileID,
                            accountID: accountID,
                            waiters: [waiterID: continuation]
                        )
                    }
                    scheduleFlushIfNeeded()
                }
            } onCancel: {
                Task { await self.cancelWaiter(key: key, waiterID: waiterID) }
            }
        }

        private func scheduleFlushIfNeeded() {
            guard !flushScheduled else { return }
            flushScheduled = true
            let delay = gatherNanoseconds
            Task.detached(priority: .utility) { [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                await self?.flush()
            }
        }

        private func cancelWaiter(key: String, waiterID: UUID) {
            guard var item = pending[key], let continuation = item.waiters.removeValue(forKey: waiterID) else { return }
            if item.waiters.isEmpty {
                pending.removeValue(forKey: key)
            } else {
                pending[key] = item
            }
            continuation.resume(returning: nil)
        }

        private func flush() async {
            flushScheduled = false
            guard !pending.isEmpty else { return }
            let items = Array(pending.values)
            pending.removeAll()
            var byAccount: [String: [PendingRequest]] = [:]
            var accountOrder: [String] = []
            for item in items {
                if byAccount[item.accountID] == nil { accountOrder.append(item.accountID) }
                byAccount[item.accountID, default: []].append(item)
            }
            for accountID in accountOrder {
                let accountItems = byAccount[accountID] ?? []
                for batch in Peach115DownurlBatchPlanner.chunk(accountItems, maxCount: Peach115DownurlBatchPlanner.onlineImageBatchSize) {
                    await resolveBatch(batch, accountID: accountID)
                }
            }
        }

        private func resolveBatch(_ batch: [PendingRequest], accountID: String) async {
            guard !batch.isEmpty else { return }
            do {
                let sourceMap = try await Peach115Client.shared.resolvePlaybackSources(
                    pickCodes: batch.map(\.pickCode),
                    fileIDs: batch.map(\.fileID),
                    accountID: accountID
                )
                for item in batch {
                    let key = item.fileID.isEmpty ? item.pickCode : item.fileID
                    let sources = sourceMap[key] ?? sourceMap[item.pickCode]
                    resume(item, sources: sources)
                }
            } catch {
                if !Task.isCancelled {
                    PeachLog("115 在线产物批量取链失败 batch=\(batch.count) error=\(error.localizedDescription)，等待外层有限重试（不逐条补发取链）")
                }
                for item in batch { resume(item, sources: nil) }
            }
        }

        private func resume(_ item: PendingRequest, sources: [Peach115PlaybackSource]?) {
            for (_, continuation) in item.waiters {
                continuation.resume(returning: sources)
            }
        }
    }

    private init() {
        cache.countLimit = 512
        cache.totalCostLimit = 128 * 1024 * 1024
    }

    public func cachedImage(for urlString: String) -> UIImage? {
        cache.object(forKey: urlString as NSString)
    }

    public func evictAll() {
        cache.removeAllObjects()
        lock.lock()
        let tasks = inflight.values.map(\.task)
        inflight.removeAll()
        lock.unlock()
        tasks.forEach { $0.cancel() }
    }

    public func image(for urlString: String) async -> UIImage? {
        guard Peach115OnlineArtifactSource.is115OnlineURL(urlString) else { return nil }
        if let cached = cachedImage(for: urlString) { return cached }
        let task = taskFor(urlString)
        return await task.value
    }

    private func withInflightLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func taskFor(_ urlString: String) -> Task<UIImage?, Never> {
        if let existing = withInflightLock({ inflight[urlString] }) {
            return existing.task
        }
        let token = UUID()
        let task = Task<UIImage?, Never>.detached(priority: .utility) { [weak self] in
            guard let self else { return nil }
            return await self.fetchImage(urlString)
        }
        withInflightLock {
            inflight[urlString] = Inflight(id: token, task: task)
        }
        Task.detached(priority: .utility) { [weak self] in
            _ = await task.value
            guard let self else { return }
            self.withInflightLock {
                if self.inflight[urlString]?.id == token {
                    self.inflight.removeValue(forKey: urlString)
                }
            }
        }
        return task
    }

    private func fetchImage(_ urlString: String) async -> UIImage? {
        guard let ref = Peach115OnlineArtifactSource.parse(urlString) else { return nil }
        if let cached = cachedImage(for: urlString) { return cached }
        guard await gate.acquire() else { return nil }
        defer { Task { await self.gate.release() } }
        for attempt in 0..<2 {
            if Task.isCancelled { return nil }
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { return nil }
            }
            do {
                let sources = await sourceBatcher.resolve(
                    pickCode: ref.pickCode,
                    fileID: ref.fileID,
                    accountID: ref.accountID
                )
                if Task.isCancelled { return nil }
                guard let sources else {
                    if Peach115RateGate.shared.downurlCooldownRemaining > 0 { return nil }
                    continue
                }
                guard let source = sources.first else { continue }
                let data = try await Peach115Client.shared.downloadData(
                    urlString: source.urlString,
                    headers: source.headers,
                    timeout: 25,
                    maxBytes: 20 * 1024 * 1024
                )
                if Task.isCancelled { return nil }
                guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { continue }
                let cost = min(data.count, 24 * 1024 * 1024)
                cache.setObject(image, forKey: urlString as NSString, cost: cost)
                PeachLog("115 在线产物图片读取成功 name=\(ref.name.isEmpty ? ref.pickCode : ref.name) bytes=\(data.count)（内存缓存，不落盘）")
                return image
            } catch {
                if Task.isCancelled { return nil }
                PeachLog("115 在线产物图片读取失败 name=\(ref.name.isEmpty ? ref.pickCode : ref.name) attempt=\(attempt + 1) error=\(error.localizedDescription)")
            }
        }
        return nil
    }
}