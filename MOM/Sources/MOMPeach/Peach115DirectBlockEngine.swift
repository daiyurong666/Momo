import Foundation
import Dispatch

// MARK: - 115 直链分块 Range 引擎
//
// 115 CDN 对同一账号/直链的上游并发连接上限为 2：超过 2 条并发 Range 时，
// 第 3 条起返回 HTTP 403 `{"status":403,"message":"115 pmt 3-2"}`。
// AVPlayer 会同时发起 `bytes=0-1`、整段长流、尾部 moov 与拖动后的 Range，
// 直接透传必然撞上 403，表现为起播失败与快进卡死。
//
// 这里把 115 直链切成固定 4MB 分块：
// - 全局最多 2 条上游短连接（任一块完成后立刻释放槽位）；
// - 所有本地 Range 都从共享 LRU 分块缓存取数，首块/尾块/拖动块自动去重；
// - 首块、拖动后的新 Range 优先级高于长流后续块，必要时抢占纯预取任务；
// - 遇 403 pmt 自动把并发降到 1、短退避重试，恢复后再回到 2；
// - 详情页可预热首块 + 尾块（mp4 moov），点击起播直接命中缓存。
//
// 本文件只依赖 Foundation/Dispatch，可在 Linux Swift 下与项目源码一起编译实测。

public struct Peach115DirectBlockHead: Sendable {
    public let status: Int
    /// 键统一小写。
    public let headers: [String: String]
    public let errorBody: String?

    public init(status: Int, headers: [String: String], errorBody: String?) {
        self.status = status
        var lower: [String: String] = [:]
        for (key, value) in headers { lower[key.lowercased()] = value }
        self.headers = lower
        self.errorBody = errorBody
    }
}

public struct Peach115DirectEngineError: LocalizedError, Sendable {
    public let message: String
    public let httpStatus: Int?
    public let headers: [String: String]
    public let errorBody: String?

    public init(_ message: String, httpStatus: Int? = nil, headers: [String: String] = [:], errorBody: String? = nil) {
        self.message = message
        self.httpStatus = httpStatus
        self.headers = headers
        self.errorBody = errorBody
    }

    public var errorDescription: String? { message }
}

public struct Peach115DirectBlockPayload: Sendable {
    public let data: Data
    public let totalSize: Int64
    public let contentType: String
    public let blockStart: Int64
}

/// 单次分块请求：给定远程 URL、请求头与 `Range: bytes=a-b`，收到响应头/响应体/错误后回调。
/// 返回取消闭包；取消后不得再回调（或回调会被引擎忽略）。
public typealias Peach115DirectFetcher = (
    _ remote: URL,
    _ headers: [String: String],
    _ range: String,
    _ queue: DispatchQueue,
    _ completion: @escaping (Peach115DirectBlockHead?, Data?, Error?) -> Void
) -> () -> Void

public final class Peach115DirectBlockEngine: @unchecked Sendable {
    public static let defaultBlockSize: Int = 4 * 1024 * 1024

    private struct Meta {
        var totalSize: Int64
        var contentType: String
        var effectiveURL: URL
    }

    private struct BlockKey: Hashable {
        let urlKey: String
        let index: Int
    }

    private enum Priority: Int, Comparable {
        case urgent = 0
        case stream = 1
        case prefetch = 2
        static func < (lhs: Priority, rhs: Priority) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private final class FetchJob {
        let key: BlockKey
        let remote: URL
        let headers: [String: String]
        let index: Int
        var priority: Priority
        var seq: UInt64
        var waiters: [Int64: (Result<Peach115DirectBlockPayload, Peach115DirectEngineError>) -> Void] = [:]
        var cancelFetch: (() -> Void)?
        var running = false
        var cancelled = false
        var attempts = 0

        init(key: BlockKey, remote: URL, headers: [String: String], index: Int, priority: Priority, seq: UInt64) {
            self.key = key
            self.remote = remote
            self.headers = headers
            self.index = index
            self.priority = priority
            self.seq = seq
        }
    }

    private final class StreamContext {
        let token: Int64
        let urlKey: String
        let remote: URL
        let headers: [String: String]
        let rangeHeader: String?
        let callerQueue: DispatchQueue
        let onHead: (Int, [String: String]) -> Void
        let onData: (Data) -> Void
        let onComplete: (Error?) -> Void
        var cancelled = false
        var headSent = false
        var waiterID: Int64?
        var cursor: Int64 = 0
        var rangeStart: Int64 = 0
        var rangeEnd: Int64 = 0
        var wantsPartialContent = false
        var firstBlockStart: Int64 = 0

        init(
            token: Int64,
            urlKey: String,
            remote: URL,
            headers: [String: String],
            rangeHeader: String?,
            callerQueue: DispatchQueue,
            onHead: @escaping (Int, [String: String]) -> Void,
            onData: @escaping (Data) -> Void,
            onComplete: @escaping (Error?) -> Void
        ) {
            self.token = token
            self.urlKey = urlKey
            self.remote = remote
            self.headers = headers
            self.rangeHeader = rangeHeader
            self.callerQueue = callerQueue
            self.onHead = onHead
            self.onData = onData
            self.onComplete = onComplete
        }
    }

    private struct RangeRequest {
        var hasRange = false
        var start: Int64?
        var end: Int64?
        var suffix: Int64?
    }

    private let engineQueue = DispatchQueue(label: "mom.peach.115.direct.block.engine", qos: .userInitiated)
    private let fetcher: Peach115DirectFetcher
    private let blockSize: Int
    private let maxCacheBytes: Int
    private let maxConcurrent: Int
    private let log: (String) -> Void

    private var cache: [BlockKey: Data] = [:]
    private var cacheOrder: [BlockKey] = []
    private var cacheBytes = 0
    private var metas: [String: Meta] = [:]
    private var jobs: [BlockKey: FetchJob] = [:]
    private var waitingQueue: [FetchJob] = []
    private var activeJobs: [BlockKey: FetchJob] = [:]
    private var jobsByWaiter: [Int64: BlockKey] = [:]
    private var streams: [Int64: StreamContext] = [:]
    private var nextToken: Int64 = 1
    private var nextSeq: UInt64 = 1
    private var downgradeUntil: TimeInterval = 0
    private var lastPrewarmLogAt: TimeInterval = 0
    /// 取消/抢占一条在途上游连接后短暂冷却，确保旧 TCP 已关闭再占用槽位，避免 115 看到瞬时 3 连接而返回 403 pmt。
    private var cancelCooldownUntil: TimeInterval = 0
    private var pumpScheduled = false
    private var prewarmProbing: Set<String> = []

    public init(
        blockSize: Int = Peach115DirectBlockEngine.defaultBlockSize,
        maxCacheBytes: Int = 64 * 1024 * 1024,
        maxConcurrent: Int = 2,
        fetcher: @escaping Peach115DirectFetcher,
        log: @escaping (String) -> Void = { _ in }
    ) {
        self.blockSize = max(256 * 1024, blockSize)
        self.maxCacheBytes = max(self.blockSize * 4, maxCacheBytes)
        self.maxConcurrent = max(1, maxConcurrent)
        self.fetcher = fetcher
        self.log = log
    }

    // MARK: - 对外入口

    /// 流式读取 115 直链的一段 Range；回调按顺序投递到 `queue`。
    /// 返回取消闭包，取消后尽快停止后续分块请求（正在回源的单块最多浪费一个 4MB 短连接）。
    public func stream(
        remote: URL,
        headers: [String: String],
        range: String?,
        queue: DispatchQueue,
        onHead: @escaping (Int, [String: String]) -> Void,
        onData: @escaping (Data) -> Void,
        onComplete: @escaping (Error?) -> Void
    ) -> () -> Void {
        let token: Int64 = engineQueue.sync {
            let value = nextToken
            nextToken += 1
            return value
        }
        let info = Self.makeKeyInfo(remote: remote, headers: headers)
        let ctx = StreamContext(
            token: token,
            urlKey: info.urlKey,
            remote: remote,
            headers: headers,
            rangeHeader: range,
            callerQueue: queue,
            onHead: onHead,
            onData: onData,
            onComplete: onComplete
        )
        engineQueue.async { [weak self] in
            guard let self else { return }
            self.streams[token] = ctx
            self.beginStream(ctx)
        }
        return { [weak self] in
            self?.engineQueue.async { [weak self] in
                self?.cancelStream(token: token)
            }
        }
    }

    /// 详情页预热：先用 64 字节探测拿到文件总长与 MP4 顶层布局，同时启动首块与 moov 区间预取，
    /// 让两条 115 上游连接从预热第一刻起就并行工作（不再等 4MB 首块下完才并发）。
    public func prewarm(remote: URL, headers: [String: String]) {
        let info = Self.makeKeyInfo(remote: remote, headers: headers)
        engineQueue.async { [weak self] in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if now - self.lastPrewarmLogAt > 1.0 {
                self.lastPrewarmLogAt = now
                self.log("[115分块引擎] 预热开始 host=\(remote.host ?? "-")")
            }
            let urlKey = info.urlKey
            let existing = self.cache[BlockKey(urlKey: urlKey, index: 0)]
            if let data = existing, let meta = self.metas[urlKey] {
                let plan = self.prefetchPlan(totalSize: meta.totalSize, firstBytes: data, tailIndex: Int((meta.totalSize - 1) / Int64(self.blockSize)))
                for index in plan.blocks { self.requestPrefetch(info: info, index: index) }
                self.log("[115分块引擎] 预热命中缓存 total=\(meta.totalSize) plan=\(plan.name) blocks=\(plan.blocks)")
                return
            }
            if self.prewarmProbing.contains(urlKey) { return }
            self.prewarmProbing.insert(urlKey)
            _ = self.fetcher(info.remote, info.headers, "bytes=0-63", self.engineQueue) { [weak self] head, data, _ in
                guard let self else { return }
                self.engineQueue.async { [weak self] in
                    guard let self else { return }
                    self.prewarmProbing.remove(urlKey)
                    if let head, head.status == 206,
                       let cr = head.headers["content-range"],
                       let parsed = Self.parseContentRange(cr), parsed.total > 0,
                       let data, !data.isEmpty {
                        let total = parsed.total
                        let contentType = head.headers["content-type"] ?? "application/octet-stream"
                        self.metas[urlKey] = Meta(totalSize: total, contentType: contentType, effectiveURL: info.remote)
                        let tailIndex = Int((total - 1) / Int64(self.blockSize))
                        let plan = self.prefetchPlan(totalSize: total, firstBytes: data, tailIndex: tailIndex)
                        for index in plan.blocks { self.requestPrefetch(info: info, index: index) }
                        self.log("[115分块引擎] 预热探测完成 total=\(total) tailBlock=\(tailIndex) plan=\(plan.name) blocks=\(plan.blocks)")
                        let waiter: (Result<Peach115DirectBlockPayload, Peach115DirectEngineError>) -> Void = { result in
                            switch result {
                            case .success:
                                self.log("[115分块引擎] 预热首块完成 total=\(total) tailBlock=\(tailIndex) plan=\(plan.name) blocks=\(plan.blocks)")
                            case .failure(let error):
                                self.log("[115分块引擎] 预热首块失败 host=\(remote.host ?? "-") error=\(error.localizedDescription)")
                            }
                        }
                        _ = self.requestBlock(info: info, index: 0, priority: .stream, waiter: waiter)
                        return
                    }
                    // 探测失败：回退到“先拉首块再按首块布局规划”的旧路径。
                    self.log("[115分块引擎] 预热探测失败，回退首块探测 host=\(remote.host ?? "-")")
                    let fallbackWaiter: (Result<Peach115DirectBlockPayload, Peach115DirectEngineError>) -> Void = { result in
                        switch result {
                        case .success(let payload):
                            let total = payload.totalSize
                            guard total > 0 else { return }
                            let tailIndex = Int((total - 1) / Int64(self.blockSize))
                            let plan = self.prefetchPlan(totalSize: total, firstBytes: payload.data, tailIndex: tailIndex)
                            for index in plan.blocks { self.requestPrefetch(info: info, index: index) }
                            self.log("[115分块引擎] 预热首块完成 total=\(total) tailBlock=\(tailIndex) plan=\(plan.name) blocks=\(plan.blocks)")
                        case .failure(let error):
                            self.log("[115分块引擎] 预热首块失败 host=\(remote.host ?? "-") error=\(error.localizedDescription)")
                        }
                    }
                    _ = self.requestBlock(info: info, index: 0, priority: .stream, waiter: fallbackWaiter)
                }
            }
        }
    }

    /// 根据首部顶层 MP4 box 决定预热范围：
    /// - faststart（`ftyp` 后紧跟 `moov`，moov 4.5–22MB）预热 moov 覆盖的块，并确保 moov 结束后的当前/下一块里至少有 1MB mdat 首帧数据；
    /// - 普通 MP4（`mdat` 在前、`moov` 在尾）从 `mdat` 头部长度推出精确 moov 起始块，按顺序预热 moov 覆盖块，再补块 1 供连续播放。
    private func prefetchPlan(totalSize: Int64, firstBytes: Data, tailIndex: Int) -> (name: String, blocks: [Int]) {
        let bs = Int64(blockSize)
        var offset = 0
        var boxes = 0
        while offset + 8 <= firstBytes.count, boxes < 4 {
            let size32 = Self.readUInt32BE(firstBytes, offset)
            let type = String(bytes: firstBytes[(offset + 4)..<(offset + 8)], encoding: .ascii) ?? ""
            var header = 8
            var boxSize: Int64
            if size32 == 1 {
                guard offset + 16 <= firstBytes.count else { break }
                boxSize = Int64(bitPattern: Self.readUInt64BE(firstBytes, offset + 8))
                header = 16
            } else if size32 == 0 {
                boxSize = totalSize - Int64(offset)
            } else {
                boxSize = Int64(size32)
            }
            guard boxSize >= Int64(header) else { break }
            if type == "moov" {
                let end = Int64(offset) + boxSize
                guard end <= totalSize else { break }
                let moovLast = Int((end + bs - 1) / bs) - 1
                let remainingInLast = Int64(moovLast + 1) * bs - end
                let extra = remainingInLast >= 1_048_576 ? 0 : 1
                let last = min(tailIndex, min(moovLast + extra, 7))
                let blocks = last >= 1 ? Array(1...last) : []
                return ("faststart-moov+\(extra)", blocks)
            }
            if type == "mdat" {
                let moovOffset = Int64(offset) + boxSize
                guard moovOffset < totalSize else { break }
                let startBlock = Int(moovOffset / bs)
                var blocks: [Int] = []
                if startBlock <= tailIndex {
                    for index in max(1, startBlock)...tailIndex { blocks.append(index) }
                }
                if tailIndex > 1 && !blocks.contains(1) { blocks.append(1) }
                return ("tail-moov-\(startBlock)", blocks)
            }
            let next = Int64(offset) + boxSize
            guard next <= Int64(firstBytes.count), next <= Int64(Int.max) else { break }
            offset = Int(next)
            boxes += 1
        }
        var blocks: [Int] = []
        for delta in 0..<5 {
            let index = tailIndex - delta
            if index > 0 && !blocks.contains(index) { blocks.append(index) }
        }
        if tailIndex > 1 { blocks.append(1) }
        return ("fallback-tail", blocks)
    }

    private static func readUInt32BE(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24) | (UInt32(data[base + 1]) << 16) | (UInt32(data[base + 2]) << 8) | UInt32(data[base + 3])
    }

    private static func readUInt64BE(_ data: Data, _ offset: Int) -> UInt64 {
        guard offset + 8 <= data.count else { return 0 }
        let base = data.startIndex + offset
        var value: UInt64 = 0
        for i in 0..<8 { value = (value << 8) | UInt64(data[base + i]) }
        return value
    }

    // MARK: - 流式发射

    private func beginStream(_ ctx: StreamContext) {
        guard !ctx.cancelled else { return }
        let parsed = Self.parseRange(ctx.rangeHeader)
        if parsed.hasRange, let suffix = parsed.suffix {
            // `bytes=-N` 需要先知道文件总长；首块响应会给出 Content-Range 总长。
            let waiter: (Result<Peach115DirectBlockPayload, Peach115DirectEngineError>) -> Void = { [weak self, weak ctx] result in
                guard let self, let ctx, !ctx.cancelled else { return }
                switch result {
                case .success(let payload):
                    self.beginStreamWithFirstPayload(ctx, payload: payload, parsed: parsed, suffix: suffix)
                case .failure(let error):
                    self.failStreamBeforeHead(ctx, error: error)
                }
            }
            ctx.waiterID = requestBlock(info: Self.makeKeyInfo(remote: ctx.remote, headers: ctx.headers), index: 0, priority: .urgent, waiter: waiter)
            return
        }
        let start = max(0, parsed.start ?? 0)
        let firstIndex = Int(start / Int64(blockSize))
        ctx.firstBlockStart = Int64(firstIndex * blockSize)
        let waiter: (Result<Peach115DirectBlockPayload, Peach115DirectEngineError>) -> Void = { [weak self, weak ctx] result in
            guard let self, let ctx, !ctx.cancelled else { return }
            switch result {
            case .success(let payload):
                self.beginStreamWithFirstPayload(ctx, payload: payload, parsed: parsed, suffix: nil)
            case .failure(let error):
                self.failStreamBeforeHead(ctx, error: error)
            }
        }
        ctx.waiterID = requestBlock(info: Self.makeKeyInfo(remote: ctx.remote, headers: ctx.headers), index: firstIndex, priority: .urgent, waiter: waiter)
    }

    private func beginStreamWithFirstPayload(
        _ ctx: StreamContext,
        payload: Peach115DirectBlockPayload,
        parsed: RangeRequest,
        suffix: Int64?
    ) {
        guard !ctx.cancelled else { return }
        ctx.waiterID = nil
        let total = payload.totalSize
        guard total > 0 else {
            failStreamBeforeHead(ctx, error: Peach115DirectEngineError("115 分块响应缺少文件总长"))
            return
        }
        var start: Int64 = 0
        var end: Int64 = total - 1
        var wantsPartial = false
        if parsed.hasRange {
            wantsPartial = true
            if let suffix {
                start = max(0, total - suffix)
                end = total - 1
            } else {
                start = max(0, parsed.start ?? 0)
                if let requestedEnd = parsed.end {
                    end = min(requestedEnd, total - 1)
                }
            }
        }
        guard start <= end, start < total else {
            failStreamBeforeHead(ctx, error: Peach115DirectEngineError("115 Range 超出文件范围", httpStatus: 416))
            return
        }
        ctx.rangeStart = start
        ctx.rangeEnd = end
        ctx.cursor = start
        ctx.wantsPartialContent = wantsPartial
        ctx.headSent = true

        var responseHeaders: [String: String] = [
            "accept-ranges": "bytes",
            "content-type": payload.contentType,
            "content-length": String(end - start + 1),
        ]
        if wantsPartial {
            responseHeaders["content-range"] = "bytes \(start)-\(end)/\(total)"
        }
        let status = wantsPartial ? 206 : 200
        let callerQueue = ctx.callerQueue
        let onHead = ctx.onHead
        let headersForHead = responseHeaders
        callerQueue.async {
            onHead(status, headersForHead)
        }

        // 首块可能不在请求起点块（例如 `bytes=-N` 先取了 block0，而真正区间在尾部），
        // 先把首块发射逻辑交给统一的 `emit(payload:)`：仅当 payload 覆盖 cursor 时才发送数据。
        emit(ctx, payload: payload)
    }

    private func emit(_ ctx: StreamContext, payload: Peach115DirectBlockPayload) {
        guard !ctx.cancelled else { return }
        if ctx.cursor > ctx.rangeEnd {
            finishStream(ctx, error: nil)
            return
        }
        if ctx.cursor >= payload.blockStart, ctx.cursor < payload.blockStart + Int64(payload.data.count) {
            let offset = Int(ctx.cursor - payload.blockStart)
            let remainingInRequest = ctx.rangeEnd - ctx.cursor + 1
            let remainingInBlock = payload.data.count - offset
            let take = Int(min(Int64(remainingInBlock), remainingInRequest))
            if take > 0 {
                let chunk = payload.data.subdata(in: offset..<(offset + take))
                ctx.cursor += Int64(take)
                let callerQueue = ctx.callerQueue
                let onData = ctx.onData
                callerQueue.async { onData(chunk) }
            }
        }
        guard !ctx.cancelled else { return }
        if ctx.cursor > ctx.rangeEnd {
            finishStream(ctx, error: nil)
            return
        }
        let nextIndex = Int(ctx.cursor / Int64(blockSize))
        let expectedStart = Int64(nextIndex * blockSize)
        let payloadIndex = Int(payload.blockStart / Int64(blockSize))
        if nextIndex == payloadIndex {
            // 同一个分块仍未覆盖 cursor，说明服务端返回的分块长度不足，继续请求会死循环。
            finishStream(ctx, error: Peach115DirectEngineError("115 分块长度不足 cursor=\(ctx.cursor) blockStart=\(payload.blockStart) bytes=\(payload.data.count)"))
            return
        }
        guard expectedStart < payload.totalSize else {
            finishStream(ctx, error: nil)
            return
        }
        let info = Self.makeKeyInfo(remote: ctx.remote, headers: ctx.headers)
        // 预取下一块（不占 waiter，可被新拖动 Range 抢占），再等待当前需要的块。
        let nextAfter = nextIndex + 1
        if Int64(nextAfter) * Int64(blockSize) < payload.totalSize {
            requestPrefetch(info: info, index: nextAfter)
        }
        let waiter: (Result<Peach115DirectBlockPayload, Peach115DirectEngineError>) -> Void = { [weak self, weak ctx] result in
            guard let self, let ctx, !ctx.cancelled else { return }
            ctx.waiterID = nil
            switch result {
            case .success(let nextPayload):
                self.emit(ctx, payload: nextPayload)
            case .failure(let error):
                self.finishStream(ctx, error: error)
            }
        }
        ctx.waiterID = requestBlock(info: info, index: nextIndex, priority: .stream, waiter: waiter)
    }

    private func finishStream(_ ctx: StreamContext, error: Error?) {
        guard !ctx.cancelled else { return }
        ctx.cancelled = true
        if let waiterID = ctx.waiterID {
            cancelWaiter(waiterID)
            ctx.waiterID = nil
        }
        streams.removeValue(forKey: ctx.token)
        let callerQueue = ctx.callerQueue
        let onComplete = ctx.onComplete
        if let engineError = error as? Peach115DirectEngineError, let status = engineError.httpStatus, !ctx.headSent {
            let onHead = ctx.onHead
            let headers = engineError.headers
            callerQueue.async {
                onHead(status, headers)
                onComplete(nil)
            }
        } else {
            callerQueue.async { onComplete(error) }
        }
    }

    private func failStreamBeforeHead(_ ctx: StreamContext, error: Peach115DirectEngineError) {
        guard !ctx.cancelled else { return }
        ctx.cancelled = true
        if let waiterID = ctx.waiterID {
            cancelWaiter(waiterID)
            ctx.waiterID = nil
        }
        streams.removeValue(forKey: ctx.token)
        let callerQueue = ctx.callerQueue
        let onHead = ctx.onHead
        let onComplete = ctx.onComplete
        if let status = error.httpStatus {
            callerQueue.async {
                onHead(status, error.headers)
                onComplete(nil)
            }
        } else {
            callerQueue.async { onComplete(error) }
        }
    }

    private func cancelStream(token: Int64) {
        guard let ctx = streams[token] else { return }
        ctx.cancelled = true
        if let waiterID = ctx.waiterID {
            cancelWaiter(waiterID)
            ctx.waiterID = nil
        }
        streams.removeValue(forKey: token)
    }

    // MARK: - 分块调度

    private struct KeyInfo {
        let urlKey: String
        let remote: URL
        let headers: [String: String]
    }

    private static func makeKeyInfo(remote: URL, headers: [String: String]) -> KeyInfo {
        var cookie = ""
        for (key, value) in headers where key.lowercased() == "cookie" { cookie = value; break }
        var ua = ""
        for (key, value) in headers where key.lowercased() == "user-agent" { ua = value; break }
        var referer = ""
        for (key, value) in headers where key.lowercased() == "referer" { referer = value; break }
        // 同一 URL 下 Cookie/UA/Referer 变化时不能复用旧分块，避免鉴权切换后命中脏缓存。
        let fingerprint = "\(cookie.hashValue)-\(ua.hashValue)-\(referer.hashValue)"
        return KeyInfo(urlKey: remote.absoluteString + "|" + fingerprint, remote: remote, headers: headers)
    }

    private func requestPrefetch(info: KeyInfo, index: Int) {
        guard index >= 0 else { return }
        let key = BlockKey(urlKey: info.urlKey, index: index)
        if cache[key] != nil { return }
        if jobs[key] != nil { return }
        _ = requestBlock(info: info, index: index, priority: .prefetch, waiter: nil)
    }

    @discardableResult
    private func requestBlock(
        info: KeyInfo,
        index: Int,
        priority: Priority,
        waiter: ((Result<Peach115DirectBlockPayload, Peach115DirectEngineError>) -> Void)?
    ) -> Int64? {
        let key = BlockKey(urlKey: info.urlKey, index: index)
        if let data = cache[key], let meta = metas[info.urlKey] {
            touchCache(key)
            if let waiter {
                let payload = Peach115DirectBlockPayload(
                    data: data,
                    totalSize: meta.totalSize,
                    contentType: meta.contentType,
                    blockStart: Int64(index * blockSize)
                )
                waiter(.success(payload))
            }
            return nil
        }
        let job: FetchJob
        if let existing = jobs[key] {
            job = existing
            if priority < job.priority {
                job.priority = priority
                job.seq = nextSeq
                nextSeq += 1
            }
        } else {
            job = FetchJob(
                key: key,
                remote: info.remote,
                headers: info.headers,
                index: index,
                priority: priority,
                seq: nextSeq
            )
            nextSeq += 1
            jobs[key] = job
            waitingQueue.append(job)
        }
        var waiterID: Int64?
        if let waiter {
            let id = nextToken
            nextToken += 1
            job.waiters[id] = waiter
            jobsByWaiter[id] = key
            waiterID = id
            if priority < job.priority {
                job.priority = priority
                job.seq = nextSeq
                nextSeq += 1
            }
        }
        pump()
        return waiterID
    }

    private func cancelWaiter(_ waiterID: Int64) {
        guard let key = jobsByWaiter.removeValue(forKey: waiterID),
              let job = jobs[key] else { return }
        job.waiters.removeValue(forKey: waiterID)
        if job.waiters.isEmpty && job.priority != .prefetch {
            // 已经没有本地读者的任务不再占用上游槽位。
            if job.running {
                job.cancelled = true
                activeJobs.removeValue(forKey: key)
                cancelCooldownUntil = max(cancelCooldownUntil, ProcessInfo.processInfo.systemUptime + 0.08)
                job.cancelFetch?()
                job.cancelFetch = nil
                jobs.removeValue(forKey: key)
                schedulePump(after: max(0.005, cancelCooldownUntil - ProcessInfo.processInfo.systemUptime))
                return
            } else {
                waitingQueue.removeAll { $0 === job }
                job.cancelled = true
            }
            jobs.removeValue(forKey: key)
            pump()
        }
    }

    private func schedulePump(after delay: TimeInterval) {
        if pumpScheduled { return }
        pumpScheduled = true
        engineQueue.asyncAfter(deadline: .now() + max(0.005, delay)) { [weak self] in
            guard let self else { return }
            self.pumpScheduled = false
            self.pump()
        }
    }

    private func pump() {
        let now = ProcessInfo.processInfo.systemUptime
        if now < cancelCooldownUntil {
            schedulePump(after: cancelCooldownUntil - now + 0.004)
            return
        }
        let limit = now < downgradeUntil ? 1 : maxConcurrent

        // 新到的首块/拖动块（urgent/stream）可以抢占正在跑的纯预取分块，避免长流预取堵住快进。
        // 抢占后先冷却 80ms 再启动替代连接，确保旧连接已从 115 侧释放，不再出现瞬时 3 连接触发 403 pmt。
        if activeJobs.count >= limit {
            let hasImportantWaiting = waitingQueue.contains { $0.priority.rawValue <= Priority.stream.rawValue && !$0.cancelled }
            if hasImportantWaiting, let victim = activeJobs.values.first(where: { $0.priority == .prefetch && $0.waiters.isEmpty }) {
                victim.cancelled = true
                activeJobs.removeValue(forKey: victim.key)
                jobs.removeValue(forKey: victim.key)
                waitingQueue.removeAll { $0 === victim }
                cancelCooldownUntil = max(cancelCooldownUntil, ProcessInfo.processInfo.systemUptime + 0.08)
                victim.cancelFetch?()
                victim.cancelFetch = nil
                schedulePump(after: max(0.005, cancelCooldownUntil - ProcessInfo.processInfo.systemUptime))
                return
            }
        }

        while activeJobs.count < limit {
            guard let bestIndex = waitingQueue.enumerated()
                .filter({ !$0.element.cancelled })
                .min(by: { lhs, rhs in
                    if lhs.element.priority != rhs.element.priority {
                        return lhs.element.priority < rhs.element.priority
                    }
                    return lhs.element.seq < rhs.element.seq
                })?.offset else { break }
            let job = waitingQueue.remove(at: bestIndex)
            guard !job.cancelled, activeJobs[job.key] == nil else { continue }
            startJob(job)
        }
    }

    private func startJob(_ job: FetchJob) {
        job.running = true
        activeJobs[job.key] = job
        let start = Int64(job.index * blockSize)
        let end = start + Int64(blockSize) - 1
        let range = "bytes=\(start)-\(end)"
        let target = metas[job.key.urlKey]?.effectiveURL ?? job.remote
        let queue = engineQueue
        let cancel = fetcher(target, job.headers, range, queue) { [weak self, weak job] head, data, error in
            guard let self, let job else { return }
            self.engineQueue.async {
                self.completeJob(job, head: head, data: data, error: error)
            }
        }
        job.cancelFetch = cancel
    }

    private func completeJob(_ job: FetchJob, head: Peach115DirectBlockHead?, data: Data?, error: Error?) {
        guard activeJobs[job.key] === job, !job.cancelled else { return }
        activeJobs.removeValue(forKey: job.key)
        job.running = false
        job.cancelFetch = nil

        if let error, head == nil {
            // 传输层错误给一次轻量重试（不含 403 风控）。
            if job.attempts < 1, jobs[job.key] === job {
                job.attempts += 1
                job.seq = nextSeq
                nextSeq += 1
                let retryAt = ProcessInfo.processInfo.systemUptime + 0.2
                engineQueue.asyncAfter(deadline: .now() + 0.2) { [weak self, weak job] in
                    guard let self, let job, !job.cancelled, ProcessInfo.processInfo.systemUptime + 0.001 >= retryAt else { return }
                    if self.jobs[job.key] === job && self.activeJobs[job.key] == nil {
                        self.waitingQueue.append(job)
                        self.pump()
                    }
                }
                pump()
                return
            }
            failJob(job, error: Peach115DirectEngineError("115 分块回源失败：\(error.localizedDescription)"))
            return
        }

        let status = head?.status ?? 0
        let responseHeaders = head?.headers ?? [:]
        if status == 403 {
            let body = head?.errorBody ?? ""
            let pmt = body.contains("pmt") || body.contains("并发") || body.lowercased().contains("concurrent")
            if pmt {
                let now = ProcessInfo.processInfo.systemUptime
                downgradeUntil = max(downgradeUntil, now + 12.0)
                log("[115分块引擎] 命中并发上限 403 pmt，降为单连接重试 attempt=\(job.attempts + 1) host=\(job.remote.host ?? "-")")
                if job.attempts < 3, jobs[job.key] === job {
                    job.attempts += 1
                    job.priority = job.waiters.isEmpty ? .prefetch : job.priority
                    let delay = 0.12 * Double(job.attempts)
                    engineQueue.asyncAfter(deadline: .now() + delay) { [weak self, weak job] in
                        guard let self, let job, !job.cancelled, self.jobs[job.key] === job, self.activeJobs[job.key] == nil else { return }
                        job.seq = self.nextSeq
                        self.nextSeq += 1
                        self.waitingQueue.append(job)
                        self.pump()
                    }
                    pump()
                    return
                }
            }
            failJob(
                job,
                error: Peach115DirectEngineError(
                    "115 回源拒绝 status=403 \(body.prefix(120))",
                    httpStatus: 403,
                    headers: responseHeaders,
                    errorBody: body
                )
            )
            return
        }
        if status == 429 || status == 500 || status == 502 || status == 503 || status == 504 {
            if job.attempts < 2, jobs[job.key] === job {
                job.attempts += 1
                let delay = 0.25 * Double(job.attempts)
                engineQueue.asyncAfter(deadline: .now() + delay) { [weak self, weak job] in
                    guard let self, let job, !job.cancelled, self.jobs[job.key] === job, self.activeJobs[job.key] == nil else { return }
                    job.seq = self.nextSeq
                    self.nextSeq += 1
                    self.waitingQueue.append(job)
                    self.pump()
                }
                pump()
                return
            }
        }
        guard status == 200 || status == 206 else {
            let body = head?.errorBody ?? ""
            failJob(
                job,
                error: Peach115DirectEngineError(
                    "115 分块回源返回 HTTP \(status) \(body.prefix(120))",
                    httpStatus: status,
                    headers: responseHeaders,
                    errorBody: body
                )
            )
            return
        }
        guard let data, !data.isEmpty else {
            failJob(job, error: Peach115DirectEngineError("115 分块响应体为空"))
            return
        }
        let expectedStart = Int64(job.index * blockSize)
        var totalSize: Int64 = 0
        var contentStart: Int64 = expectedStart
        var contentType = responseHeaders["content-type"] ?? "application/octet-stream"
        if status == 206 {
            guard let cr = responseHeaders["content-range"],
                  let parsed = Self.parseContentRange(cr) else {
                failJob(job, error: Peach115DirectEngineError("115 分块响应缺少 Content-Range"))
                return
            }
            contentStart = parsed.start
            totalSize = parsed.total
            guard contentStart == expectedStart else {
                failJob(job, error: Peach115DirectEngineError("115 分块起点不匹配 expected=\(expectedStart) got=\(contentStart)"))
                return
            }
        } else {
            // 200 只有在请求首块且文件本身小于等于一块时才可接受；否则说明服务端忽略了 Range。
            guard expectedStart == 0, data.count <= blockSize else {
                failJob(job, error: Peach115DirectEngineError("115 回源忽略 Range，拒绝缓冲整文件"))
                return
            }
            contentStart = 0
            totalSize = Int64(data.count)
        }
        guard data.count <= blockSize else {
            failJob(job, error: Peach115DirectEngineError("115 分块响应超出块大小 bytes=\(data.count)"))
            return
        }
        guard totalSize > contentStart else {
            failJob(job, error: Peach115DirectEngineError("115 分块响应总长无效 total=\(totalSize)"))
            return
        }
        if contentType.isEmpty { contentType = "application/octet-stream" }

        if let existing = metas[job.key.urlKey], existing.totalSize != totalSize {
            // 远端文件被替换：旧分块全部作废，避免拼接出损坏数据。
            log("[115分块引擎] 文件总长变化 \(existing.totalSize)→\(totalSize)，清空旧分块")
            let prefix = job.key.urlKey
            for key in cache.keys where key.urlKey == prefix {
                if let old = cache.removeValue(forKey: key) { cacheBytes -= old.count }
            }
            cacheOrder.removeAll { $0.urlKey == prefix }
        }
        metas[job.key.urlKey] = Meta(totalSize: totalSize, contentType: contentType, effectiveURL: job.remote)

        let payload = Peach115DirectBlockPayload(
            data: data,
            totalSize: totalSize,
            contentType: contentType,
            blockStart: expectedStart
        )
        cacheStore(data, for: job.key)

        let waiters = job.waiters
        job.waiters.removeAll()
        for id in waiters.keys {
            jobsByWaiter.removeValue(forKey: id)
        }
        jobs.removeValue(forKey: job.key)
        for waiter in waiters.values {
            waiter(.success(payload))
        }
        pump()
    }

    private func failJob(_ job: FetchJob, error: Peach115DirectEngineError) {
        let waiters = job.waiters
        job.waiters.removeAll()
        for id in waiters.keys { jobsByWaiter.removeValue(forKey: id) }
        jobs.removeValue(forKey: job.key)
        waitingQueue.removeAll { $0 === job }
        for waiter in waiters.values {
            waiter(.failure(error))
        }
        if waiters.isEmpty {
            log("[115分块引擎] 预取失败 host=\(job.remote.host ?? "-") block=\(job.index) error=\(error.localizedDescription)")
        }
        pump()
    }

    // MARK: - LRU 缓存

    private func touchCache(_ key: BlockKey) {
        if let index = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: index)
        }
        cacheOrder.append(key)
    }

    private func cacheStore(_ data: Data, for key: BlockKey) {
        if let old = cache.removeValue(forKey: key) {
            cacheBytes -= old.count
            if let index = cacheOrder.firstIndex(of: key) { cacheOrder.remove(at: index) }
        }
        cache[key] = data
        cacheOrder.append(key)
        cacheBytes += data.count
        while cacheBytes > maxCacheBytes, let oldest = cacheOrder.first {
            cacheOrder.removeFirst()
            if let removed = cache.removeValue(forKey: oldest) {
                cacheBytes -= removed.count
            }
        }
    }

    // MARK: - 头部解析

    private static func parseRange(_ raw: String?) -> RangeRequest {
        guard let raw, !raw.isEmpty else { return RangeRequest() }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return RangeRequest() }
        let body = trimmed.dropFirst(6)
        guard !body.contains(",") else { return RangeRequest() }
        let pieces = body.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard pieces.count == 2 else { return RangeRequest() }
        let left = String(pieces[0]).trimmingCharacters(in: .whitespaces)
        let right = String(pieces[1]).trimmingCharacters(in: .whitespaces)
        if left.isEmpty {
            guard let n = Int64(right), n > 0 else { return RangeRequest() }
            return RangeRequest(hasRange: true, start: nil, end: nil, suffix: n)
        }
        guard let start = Int64(left), start >= 0 else { return RangeRequest() }
        var end: Int64?
        if !right.isEmpty {
            guard let value = Int64(right), value >= start else { return RangeRequest() }
            end = value
        }
        return RangeRequest(hasRange: true, start: start, end: end, suffix: nil)
    }

    private static func parseContentRange(_ raw: String) -> (start: Int64, end: Int64, total: Int64)? {
        let lower = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard lower.hasPrefix("bytes ") else { return nil }
        let body = lower.dropFirst(6)
        let pieces = body.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard pieces.count == 2, let total = Int64(pieces[1]) else { return nil }
        let bounds = pieces[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]) else { return nil }
        return (start, end, total)
    }
}