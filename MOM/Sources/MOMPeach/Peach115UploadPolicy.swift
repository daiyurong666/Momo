import Foundation

/// 115 上传通道策略：MOM 的刮削产物与 STRM 索引都走同一套并发预算。
/// 115 的 OSS 直传支持多连接并发，同一个可复用票据可以按前缀并发写同一目录下的不同文件名；
/// 真正敏感的是 `sampleinitupload.php` 的突发初始化，因此把“文件并发通道”和“初始化节流”拆开：
/// - 文件级通道数由设置项 `maxUploadConcurrent`（1...6）与内存守卫共同决定，默认 4 路；
/// - 初始化请求按多条车道排队（最多 2 条），每条车道间隔 1.5 秒（合计约 1.3 次/秒），避免早期 63 次/16 秒把接口打成 405/429；
/// - 一旦仍触发 405/429，全局冷却 120 秒后自动续传，不丢任务与已上传文件。
public enum Peach115UploadPolicy {
    public static let minimumChannels = 1
    public static let maximumChannels = 6
    public static let defaultChannels = 4
    public static let maximumInitLanes = 2
    public static let initLaneGap: TimeInterval = 1.5
    public static let rateLimitPause: TimeInterval = 120.0
    public static let reusableTicketLifetime: TimeInterval = 14 * 60

    public static func clampedConfiguredChannels(_ configured: Int) -> Int {
        max(minimumChannels, min(maximumChannels, configured))
    }

    /// 设置页配置与内存守卫取更严格者；压力模式下内存守卫返回 1，自动收敛为单路。
    public static func effectiveChannels(configured: Int, memoryCap: Int) -> Int {
        let configured = clampedConfiguredChannels(configured)
        let memory = max(1, memoryCap)
        return max(minimumChannels, min(configured, memory))
    }

    public static func initLaneCount(channels: Int) -> Int {
        max(1, min(maximumInitLanes, max(1, channels)))
    }
}

/// 全局文件上传通道闸门：跨任务、跨文件限制同时进行的 OSS 直传数量。
/// 与 OperationQueue 的任务并发不同，它限制的是“文件级并发”，因此一个任务里的 NFO/封面/剧照
/// 以及多个番号任务都能共享全部通道，而不是每个任务各自串行。
public actor Peach115UploadChannelGate {
    private var limit: Int
    private var inUse = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(limit: Int) {
        self.limit = max(1, limit)
    }

    public func setLimit(_ newLimit: Int) {
        limit = max(1, newLimit)
        drainWaiters()
    }

    public var currentLimit: Int { limit }
    public var activeCount: Int { inUse }
    public var waitingCount: Int { waiters.count }

    public func acquire() async {
        if inUse < limit {
            inUse += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    public func release() {
        inUse = max(0, inUse - 1)
        drainWaiters()
    }

    private func drainWaiters() {
        while inUse < limit, !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            inUse += 1
            waiter.resume()
        }
    }
}
